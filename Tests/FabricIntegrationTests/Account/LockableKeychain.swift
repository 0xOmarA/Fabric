import FabricAccount
import FabricCore
import Synchronization

/// A keychain in memory that can be locked: while locked every call answers `errSecInteractionNotAllowed`, the
/// status a locked login keychain gives a process that may not show a dialog (EI 1.6, K3).
final class LockableKeychain: KeychainBackend {
    /// The items and the lock.
    private let state = Mutex(LockableKeychainState())

    /// An empty, unlocked keychain.
    init() {}

    /// Writes an item as login left it, without going through the custodian.
    func place(_ item: KeychainItemName, bytes: [UInt8]) {
        state.withLock { $0.items[item] = bytes }
    }

    /// Locks or unlocks the keychain.
    func set(_ lock: KeychainLock) {
        state.withLock { $0.lock = lock }
    }

    /// Reads the item.
    func read(_ item: KeychainItemName) -> KeychainRead {
        state.withLock { state in
            switch state.lock {
            case .locked: return .failed(.interactionNotAllowed)
            case .unlocked: return state.items[item].map { .found(SecretBytes($0)) } ?? .failed(.itemNotFound)
            }
        }
    }

    /// Refuses: the flows that use it never add an item.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        .interactionNotAllowed
    }

    /// Refuses: the flows that use it never mirror a watermark.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        .interactionNotAllowed
    }

    /// Refuses: the flows that use it never delete an item.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        .interactionNotAllowed
    }
}

/// Whether a `LockableKeychain` answers.
enum KeychainLock: Sendable {
    /// Every call answers `errSecInteractionNotAllowed`.
    case locked
    /// Calls answer from the items.
    case unlocked
}

/// The state of a `LockableKeychain`.
private struct LockableKeychainState {
    /// Item values.
    var items: [KeychainItemName: [UInt8]] = [:]
    /// The lock.
    var lock = KeychainLock.unlocked
}
