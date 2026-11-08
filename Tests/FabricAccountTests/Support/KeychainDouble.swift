import FabricAccount
import FabricCore
import FabricTestTime
import Foundation
import Synchronization

/// A Keychain in memory that answers each status class of EI 1.6, blocks like a pending ACL dialog (K2), and
/// lets a test overwrite an item as a foreign process could (K5), counting every call by kind (EI 4.4
/// `KeychainDouble`). Unit tests never touch the login keychain.
///
/// Calls run on the custodian's lane threads, so a test that must know a call reached the double (before it cancels
/// the caller, or moves a deadline) waits for the count with `waitForReads(atLeast:)` or `waitForUpdates(atLeast:)`:
/// the call itself resumes the wait, so it never returns early and never polls.
final class KeychainDouble: KeychainBackend {
    /// Items, behaviour and counts.
    private let state = Mutex(DoubleState())
    /// The reads so far, for `waitForReads(atLeast:)`.
    private let readCount = CountWaiters()
    /// The updates so far, for `waitForUpdates(atLeast:)`.
    private let updateCount = CountWaiters()

    /// An empty keychain that answers normally.
    init() {}

    /// Every later call answers `status` without touching the items (a locked, denied or missing keychain).
    func failEveryCall(with status: KeychainStatus) {
        state.withLock { $0.behaviour = .fails(status) }
    }

    /// Every later read blocks until `release` is signalled, then answers normally.
    func blockReads(until release: DispatchSemaphore) {
        state.withLock { $0.behaviour = .blocksReads(release) }
    }

    /// Every later update blocks until `release` is signalled, then answers normally (a write held up by the
    /// keychain past its caller's deadline).
    func blockUpdates(until release: DispatchSemaphore) {
        state.withLock { $0.behaviour = .blocksUpdates(release) }
    }

    /// Runs `hook` after every update, once its status is decided (marks when a write landed).
    func afterEveryUpdate(_ hook: @escaping @Sendable () -> Void) {
        state.withLock { $0.updateHook = hook }
    }

    /// Calls answer from the items again.
    func answerNormally() {
        state.withLock { $0.behaviour = .answers }
    }

    /// Runs `hook` at the start of every read, before the value is taken (interleaves another process).
    func onEveryRead(_ hook: @escaping @Sendable () -> Void) {
        state.withLock { $0.readHook = hook }
    }

    /// Writes `bytes` as the item's value without counting a call, as another process overwriting it would.
    func overwrite(_ item: KeychainItemName, with bytes: [UInt8]) {
        state.withLock { $0.items[item] = bytes }
    }

    /// Removes the item without counting a call.
    func removeBehindTheBack(_ item: KeychainItemName) {
        _ = state.withLock { $0.items.removeValue(forKey: item) }
    }

    /// The item's value, or `nil` when it does not exist.
    func value(of item: KeychainItemName) -> [UInt8]? {
        state.withLock { $0.items[item] }
    }

    /// The calls made so far.
    var counts: CallCounts {
        state.withLock { $0.counts }
    }

    /// Returns once `count` reads in all reached the double (before any of them blocks or answers).
    func waitForReads(atLeast count: Int) async {
        await readCount.wait(atLeast: count)
    }

    /// Returns once `count` updates in all reached the double (before any of them blocks or answers).
    func waitForUpdates(atLeast count: Int) async {
        await updateCount.wait(atLeast: count)
    }

    /// Reads the item, blocking or failing as configured.
    func read(_ item: KeychainItemName) -> KeychainRead {
        let (behaviour, hook) = state.withLock { state in
            state.counts.reads += 1
            readCount.update(to: state.counts.reads)
            return (state.behaviour, state.readHook)
        }
        hook?()
        switch behaviour {
        case .answers, .blocksUpdates:
            break
        case .fails(let status):
            return .failed(status)
        case .blocksReads(let release):
            release.wait()
            release.signal()
        }
        return state.withLock { state in
            state.items[item].map { .found(SecretBytes($0)) } ?? .failed(.itemNotFound)
        }
    }

    /// Adds the item unless it exists.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        let bytes = value.withSecretBytes { $0 }
        return state.withLock { state in
            state.counts.adds += 1
            if case .fails(let status) = state.behaviour {
                return status
            }
            guard state.items[item] == nil else {
                return .duplicateItem
            }
            state.items[item] = bytes
            return .success
        }
    }

    /// Replaces the value of an existing item, blocking first when configured to.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        let bytes = value.withSecretBytes { $0 }
        let behaviour = state.withLock { state in
            state.counts.updates += 1
            updateCount.update(to: state.counts.updates)
            return state.behaviour
        }
        if case .blocksUpdates(let release) = behaviour {
            release.wait()
            release.signal()
        }
        let (status, hook) = state.withLock { state -> (KeychainStatus, (@Sendable () -> Void)?) in
            if case .fails(let status) = state.behaviour {
                return (status, state.updateHook)
            }
            guard state.items[item] != nil else {
                return (.itemNotFound, state.updateHook)
            }
            state.items[item] = bytes
            return (.success, state.updateHook)
        }
        hook?()
        return status
    }

    /// Deletes the item.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        state.withLock { state in
            state.counts.deletes += 1
            if case .fails(let status) = state.behaviour {
                return status
            }
            return state.items.removeValue(forKey: item) == nil ? .itemNotFound : .success
        }
    }
}

/// The calls a `KeychainDouble` received.
struct CallCounts: Equatable {
    /// Reads.
    var reads = 0
    /// Adds.
    var adds = 0
    /// Updates.
    var updates = 0
    /// Deletes.
    var deletes = 0

    /// Adds, updates and deletes together.
    var writes: Int { adds + updates + deletes }
}

/// How the double answers.
private enum DoubleBehaviour {
    /// From its items.
    case answers
    /// Every call answers this status.
    case fails(KeychainStatus)
    /// Reads wait for the semaphore first.
    case blocksReads(DispatchSemaphore)
    /// Updates wait for the semaphore first.
    case blocksUpdates(DispatchSemaphore)
}

/// The double's state.
private struct DoubleState {
    /// Item values.
    var items: [KeychainItemName: [UInt8]] = [:]
    /// The configured behaviour.
    var behaviour = DoubleBehaviour.answers
    /// Runs at the start of each read.
    var readHook: (@Sendable () -> Void)?
    /// Runs at the end of each update.
    var updateHook: (@Sendable () -> Void)?
    /// The calls so far.
    var counts = CallCounts()
}
