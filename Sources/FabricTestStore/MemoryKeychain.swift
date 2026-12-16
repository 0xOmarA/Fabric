package import FabricCore
internal import Synchronization

/// A Keychain in memory with the system's add, update, read and delete semantics, which a test can lock, and which
/// outlives a simulated kill as the login keychain outlives a process (docs/TESTING.md "Crash injection", CR-W13-32).
///
/// Every call from a crash-world incarnation that is no longer alive (`CrashWorld.current`) is dropped: it changes
/// nothing, reads nothing and is answered `interactionNotAllowed`, so nothing the doomed process does after its kill
/// reaches the Keychain. Calls outside every crash world, and from a live incarnation, are served. The custodian calls
/// its backend on an item lane of its own; the lane carries the caller's crash scope (`CrashPoints.bound`), so the
/// check sees the caller's incarnation.
///
/// The items are named by service and account, so the double needs nothing above FabricStore; FabricTestDoubles adds
/// the `KeychainBackend` conformance FabricAccount's `KeyCustodian` takes.
///
/// ```swift
/// let keychain = MemoryKeychain()
/// keychain.place(MemoryKeychainItem(service: "app.fabric.test.run.account", account: key), bytes: item)
/// let custodian = KeyCustodian(backend: keychain, namespace: .testRun("run"), time: time)
/// ```
package final class MemoryKeychain: Sendable {
    /// The items, the lock and the count of dropped calls.
    private let state = Mutex(MemoryKeychainState())

    /// The scene may block an item before it reaches the store, without holding the items lock.
    private let beforeRead: @Sendable (MemoryKeychainItem) -> Void

    /// An empty, unlocked keychain.
    package init(beforeRead: @escaping @Sendable (MemoryKeychainItem) -> Void = { _ in }) {
        self.beforeRead = beforeRead
    }

    /// Copy a template's items into a new, independently writable store. No waits or failures carry over.
    package func duplicate() -> MemoryKeychain {
        let copy = MemoryKeychain()
        let items = state.withLock { $0.items }
        copy.state.withLock { $0.items = items }
        return copy
    }

    /// Every item the Keychain holds now, whatever the lock (what a test asserts is left after a sign-out, not a Keychain
    /// call).
    package var items: Set<MemoryKeychainItem> {
        state.withLock { Set($0.items.keys) }
    }

    /// Writes an item as login left it, whatever the lock and the caller (test set-up, not a Keychain call).
    package func place(_ item: MemoryKeychainItem, bytes: [UInt8]) {
        state.withLock { $0.items[item] = SecretBytes(bytes) }
    }

    /// The item's value, if any, whatever the lock (a test's look at the Keychain, not a Keychain call): the one place
    /// the double reveals what it holds.
    package func value(of item: MemoryKeychainItem) -> [UInt8]? {
        state.withLock { $0.items[item] }?.withSecretBytes { $0 }
    }

    /// Locks or unlocks: a locked keychain answers every call `interactionNotAllowed`.
    package func set(_ lock: MemoryKeychainLock) {
        state.withLock { $0.lock = lock }
    }

    /// How many calls came from a dead crash-world incarnation and were dropped.
    package var droppedCalls: Int {
        state.withLock { $0.dropped }
    }

    /// Reads an item.
    package func read(_ item: MemoryKeychainItem) -> MemoryKeychainRead {
        beforeRead(item)
        return call { state in
            state.items[item].map(MemoryKeychainRead.found) ?? .failed(.itemNotFound)
        } refused: { status in
            .failed(status)
        }
    }

    /// Adds an item without replacing an existing one.
    package func add(_ item: MemoryKeychainItem, value: SecretBytes) -> MemoryKeychainStatus {
        call { state in
            guard state.items[item] == nil else {
                return .duplicateItem
            }
            state.items[item] = value
            return .success
        } refused: { $0 }
    }

    /// Replaces an existing item.
    package func update(_ item: MemoryKeychainItem, value: SecretBytes) -> MemoryKeychainStatus {
        call { state in
            guard state.items[item] != nil else {
                return .itemNotFound
            }
            state.items[item] = value
            return .success
        } refused: { $0 }
    }

    /// Deletes an item.
    package func delete(_ item: MemoryKeychainItem) -> MemoryKeychainStatus {
        call { state in
            state.items.removeValue(forKey: item) == nil ? .itemNotFound : .success
        } refused: { $0 }
    }

    /// Serves one Keychain call with `body`, unless the caller's incarnation is dead (dropped and counted) or the
    /// keychain is locked; a refusal is answered through `refused` with its status.
    private func call<Answer>(
        _ body: (inout MemoryKeychainState) -> Answer, refused: (MemoryKeychainStatus) -> Answer
    ) -> Answer {
        let callerAlive = CrashWorld.current?.isAlive ?? true
        return state.withLock { state in
            guard callerAlive else {
                state.dropped &+= 1
                return refused(.interactionNotAllowed)
            }
            guard case .unlocked = state.lock else {
                return refused(.interactionNotAllowed)
            }
            return body(&state)
        }
    }
}

/// The service and account that name one generic-password item, as FabricAccount's `KeychainItemName` does.
package struct MemoryKeychainItem: Sendable, Hashable {
    /// `kSecAttrService`.
    package let service: String
    /// `kSecAttrAccount`.
    package let account: String

    /// The item of `account` under `service`.
    package init(service: String, account: String) {
        self.service = service
        self.account = account
    }
}

/// What a read of a `MemoryKeychain` answered.
package enum MemoryKeychainRead: Sendable {
    /// The item's value.
    case found(SecretBytes)
    /// A status other than success.
    case failed(MemoryKeychainStatus)
}

/// The statuses a `MemoryKeychain` answers, a subset of the `OSStatus` values the system Keychain returns.
package enum MemoryKeychainStatus: Sendable, Equatable {
    /// `errSecSuccess`.
    case success
    /// `errSecItemNotFound`.
    case itemNotFound
    /// `errSecDuplicateItem`.
    case duplicateItem
    /// `errSecInteractionNotAllowed`: the keychain is locked, or the calling process is dead.
    case interactionNotAllowed
}

/// Whether a `MemoryKeychain` answers.
package enum MemoryKeychainLock: Sendable, Equatable {
    /// Every call answers `interactionNotAllowed`.
    case locked
    /// Calls answer from the items.
    case unlocked
}

/// The mutable part of a `MemoryKeychain`.
private struct MemoryKeychainState: Sendable {
    /// Item values.
    var items: [MemoryKeychainItem: SecretBytes] = [:]
    /// The lock.
    var lock = MemoryKeychainLock.unlocked
    /// Calls dropped because their incarnation was dead.
    var dropped = 0
}
