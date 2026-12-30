import Foundation
import Security
import Testing
@testable import MusterCore

/// Keys and tokens share one Keychain item, so a new build asks for the password once and not once
/// per key. These use a Keychain in memory; the person's is never touched.
@Suite("Keychain store")
struct KeychainSecretStoreTests {
    final class FakeItems: KeychainItems, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String: Data]
        private var readLog: [String] = []
        private var readFailures: [String: OSStatus] = [:]
        private var writeFailure: OSStatus?
        private var deleteFailure: OSStatus?
        private var dropsWrites = false

        init(_ stored: [String: String] = [:]) { self.stored = stored.mapValues { Data($0.utf8) } }

        func read(_ account: String) throws -> Data? {
            try lock.withLock {
                readLog.append(account)
                if let status = readFailures[account] { throw KeychainError(status: status) }
                return stored[account]
            }
        }

        func write(_ data: Data, account: String) throws {
            try lock.withLock {
                if let writeFailure { throw KeychainError(status: writeFailure) }
                if !dropsWrites { stored[account] = data }
            }
        }

        func delete(_ account: String) throws {
            try lock.withLock {
                if let deleteFailure { throw KeychainError(status: deleteFailure) }
                stored[account] = nil
            }
        }

        func accounts() throws -> [String] { lock.withLock { Array(stored.keys) } }

        func failReads(of account: String, with status: OSStatus?) { lock.withLock { readFailures[account] = status } }
        func failWrites(with status: OSStatus?) { lock.withLock { writeFailure = status } }
        func loseWrites(_ loses: Bool) { lock.withLock { dropsWrites = loses } }
        func failDeletes(with status: OSStatus?) { lock.withLock { deleteFailure = status } }
        func reads(of account: String) -> Int { lock.withLock { readLog.filter { $0 == account }.count } }
        var names: Set<String> { lock.withLock { Set(stored.keys) } }
        func text(in account: String) -> String? { lock.withLock { stored[account].map { String(decoding: $0, as: UTF8.self) } } }
        var shared: [String: String]? {
            lock.withLock { stored[KeychainSecretStore.sharedAccount].flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } }
        }
    }

    private let shared = KeychainSecretStore.sharedAccount

    @Test func keysShareOneItemReadOnce() throws {
        let items = FakeItems()
        let store = KeychainSecretStore(items: items)
        try store.setSecret("sk-a", for: "a")
        try store.setSecret("sk-b", for: "b")
        #expect(items.names == [shared])

        let relaunched = KeychainSecretStore(items: items)
        let before = items.reads(of: shared)
        #expect(relaunched.secret(for: "a") == "sk-a")
        #expect(relaunched.secret(for: "b") == "sk-b")
        #expect(relaunched.secret(for: "missing") == nil)
        #expect(items.reads(of: shared) == before + 1)
    }

    @Test func oldItemsAreCopiedInOnce() {
        let items = FakeItems(["a": "sk-a", "b": "sk-b"])
        let store = KeychainSecretStore(items: items)
        #expect(store.secret(for: "a") == "sk-a")
        #expect(store.secret(for: "b") == "sk-b")
        #expect(items.shared == ["a": "sk-a", "b": "sk-b"])
        #expect(items.names == [shared, "a", "b"])

        // The next build reads the shared item only, so it asks once.
        let relaunched = KeychainSecretStore(items: items)
        #expect(relaunched.secret(for: "a") == "sk-a")
        #expect(relaunched.secret(for: "b") == "sk-b")
        #expect(items.reads(of: "a") == 1)
        #expect(items.reads(of: "b") == 1)
    }

    @Test func anOldItemIsStillReadWhenItsCopyFails() {
        let items = FakeItems(["a": "sk-a"])
        items.failWrites(with: errSecInteractionNotAllowed)
        #expect(KeychainSecretStore(items: items).secret(for: "a") == "sk-a")
        #expect(items.text(in: "a") == "sk-a")

        items.failWrites(with: nil)
        #expect(KeychainSecretStore(items: items).secret(for: "a") == "sk-a")
        #expect(items.shared == ["a": "sk-a"])
    }

    @Test func anOldItemThePersonRefusesIsLeftForLater() {
        let items = FakeItems(["a": "sk-a"])
        items.failReads(of: "a", with: errSecUserCanceled)
        #expect(KeychainSecretStore(items: items).secret(for: "a") == nil)
        #expect(items.names == ["a"])
        items.failReads(of: "a", with: nil)
        #expect(KeychainSecretStore(items: items).secret(for: "a") == "sk-a")
    }

    @Test func refusingTheSharedItemAsksOnceAndLosesNothing() throws {
        let items = FakeItems()
        try KeychainSecretStore(items: items).setSecret("sk-a", for: "a")
        items.failReads(of: shared, with: errSecUserCanceled)
        let before = items.reads(of: shared)

        let store = KeychainSecretStore(items: items)
        for key in ["a", "b", "c"] { #expect(store.secret(for: key) == nil) }
        #expect(items.reads(of: shared) == before + 1)
        #expect(throws: KeychainError.self) { try store.setSecret("sk-new", for: "b") }
        #expect(items.shared == ["a": "sk-a"])

        // Saving a key asks again; allowed this time, everything is back.
        items.failReads(of: shared, with: nil)
        try store.setSecret("sk-b", for: "b")
        #expect(store.secret(for: "a") == "sk-a")
    }

    @Test func aLockedKeychainIsTriedAgain() throws {
        let items = FakeItems()
        try KeychainSecretStore(items: items).setSecret("sk-a", for: "a")
        items.failReads(of: shared, with: errSecInteractionNotAllowed)
        let store = KeychainSecretStore(items: items)
        #expect(store.secret(for: "a") == nil)
        items.failReads(of: shared, with: nil)
        #expect(store.secret(for: "a") == "sk-a")
    }

    @Test func aDamagedSharedItemIsNeverWrittenOver() {
        let items = FakeItems([shared: "not json"])
        let store = KeychainSecretStore(items: items)
        #expect(store.secret(for: "a") == nil)
        #expect(throws: (any Error).self) { try store.setSecret("sk-a", for: "a") }
        #expect(items.text(in: shared) == "not json")
    }

    @Test func aDeletedKeyDoesNotComeBackFromItsOldItem() throws {
        let items = FakeItems(["a": "sk-old"])
        let store = KeychainSecretStore(items: items)
        items.failDeletes(with: errSecInteractionNotAllowed)
        #expect(throws: KeychainError.self) { try store.setSecret(nil, for: "a") }

        items.failDeletes(with: nil)
        try store.setSecret(nil, for: "a")
        #expect(store.secret(for: "a") == nil)
        #expect(KeychainSecretStore(items: items).secret(for: "a") == nil)
    }

    @Test func retiringDeletesOldItemsOnceCopied() {
        let vault = "vault.\(UUID().uuidString)"
        let items = FakeItems(["a": "sk-a", "b": "sk-b", vault: "hunter2"])
        let store = KeychainSecretStore(items: items)
        #expect(store.secret(for: "a") == "sk-a")
        store.retireOldItems()
        #expect(items.names == [shared, vault])
        #expect(items.shared == ["a": "sk-a", "b": "sk-b"])
        #expect(store.secret(for: "b") == "sk-b")
        // Already copied: deleted without reading it a second time.
        #expect(items.reads(of: "a") == 1)
    }

    @Test func retiringKeepsWhatItCannotCopy() {
        let items = FakeItems(["a": "sk-a"])
        let store = KeychainSecretStore(items: items)
        items.failWrites(with: errSecInteractionNotAllowed)
        store.retireOldItems()
        #expect(items.text(in: "a") == "sk-a")
        items.failWrites(with: nil)
        items.loseWrites(true)
        store.retireOldItems()
        #expect(items.text(in: "a") == "sk-a")
        items.loseWrites(false)
        store.retireOldItems()
        #expect(items.names == [shared])
        #expect(items.shared == ["a": "sk-a"])
    }

    @Test func retiringStopsAtARefusalAndDeletesNothing() {
        let items = FakeItems(["a": "sk-a", "b": "sk-b"])
        for key in ["a", "b"] { items.failReads(of: key, with: errSecUserCanceled) }
        KeychainSecretStore(items: items).retireOldItems()
        #expect(items.names == ["a", "b"])
        #expect(items.reads(of: "a") + items.reads(of: "b") == 1)
    }

    @Test func retiringNeedsTheSharedItemReadable() throws {
        let items = FakeItems()
        try KeychainSecretStore(items: items).setSecret("sk-new", for: "a")
        try items.write(Data("sk-old".utf8), account: "a")
        items.failReads(of: shared, with: errSecUserCanceled)
        KeychainSecretStore(items: items).retireOldItems()
        #expect(items.names == [shared, "a"])

        // The value saved last wins over the old one.
        items.failReads(of: shared, with: nil)
        KeychainSecretStore(items: items).retireOldItems()
        #expect(items.names == [shared])
        #expect(items.shared == ["a": "sk-new"])
    }

    @Test func aNewValueWinsOverTheOldItem() throws {
        let items = FakeItems(["a": "sk-old"])
        try KeychainSecretStore(items: items).setSecret("sk-new", for: "a")
        #expect(KeychainSecretStore(items: items).secret(for: "a") == "sk-new")
        #expect(items.names == [shared])
    }

    @Test func anotherMustersKeysSurviveASave() throws {
        let items = FakeItems()
        let one = KeychainSecretStore(items: items), other = KeychainSecretStore(items: items)
        #expect(one.secret(for: "a") == nil)
        try other.setSecret("sk-b", for: "b")
        try one.setSecret("sk-a", for: "a")
        #expect(items.shared == ["a": "sk-a", "b": "sk-b"])
    }

    @Test func theVaultKeepsAnItemEach() throws {
        let items = FakeItems()
        let store = KeychainSecretStore(items: items)
        let login = VaultLogin(site: "example.com", username: "marta")
        try store.setSecret("hunter2", for: login.secretKey)
        #expect(items.names == [login.secretKey])
        #expect(store.secret(for: login.secretKey) == "hunter2")
        #expect(items.reads(of: shared) == 0)
        try store.setSecret(nil, for: login.secretKey)
        #expect(items.names.isEmpty)
    }

    @Test func manyReadersAtOnceAskOnce() async throws {
        let items = FakeItems()
        try KeychainSecretStore(items: items).setSecret("sk-a", for: "a")
        let before = items.reads(of: shared)
        let store = KeychainSecretStore(items: items)
        await withTaskGroup(of: String?.self) { group in
            for _ in 0..<20 { group.addTask { store.secret(for: "a") } }
            for await value in group { #expect(value == "sk-a") }
        }
        #expect(items.reads(of: shared) == before + 1)
    }
}
