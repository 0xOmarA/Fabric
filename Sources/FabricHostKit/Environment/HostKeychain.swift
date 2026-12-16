internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import Foundation
internal import Synchronization

/// One test host's view of a shared `RunKeychain` (EI 1.6, 1.7). A locked view refuses access.
/// While a simulated permission prompt is open, reads signal `keychain` with the waiting account
/// and block their own lanes. Writes can proceed. Changing the state wakes all readers, which
/// recheck the state before looking at any item.
///
/// The file outlives the processes that use it, so a keychain built for a crash world (a `HostRig` member's,
/// docs/TESTING.md 2 "Crash injection") refuses every call of that world once it is dead, as a process that died
/// reads and writes nothing more: the call answers "not available" and the file is untouched. The check is made under
/// the file lock, so a write either landed before the death or never lands. A lane runs on its own thread, where the
/// task-local scope is gone, so the world is the one the keychain was built in.
///
/// ```swift
/// let keychain = HostKeychain(root: root, output: output)
/// let custodian = KeyCustodian(backend: keychain, namespace: .testRun("host"), time: .system)
/// ```
final class HostKeychain: KeychainBackend {
    /// Other views can read the same items while this view awaits permission.
    private let items: RunKeychain
    /// Whether this process's view answers, and the reads waiting for the user.
    private let state = Mutex(KeychainView(lock: .unlocked, waiting: []))
    /// Where a read that starts waiting is reported.
    private let output: HostOutput
    /// The crash world whose incarnation uses this keychain, absent for a process of its own (which the kernel ends).
    private let world: CrashScope?

    /// Report waiting reads to `output` and refuse access once the simulated process is gone.
    init(root: URL, output: HostOutput, world: CrashScope? = nil) {
        items = RunKeychain(root: root) { world == nil || world?.life == .alive }
        self.output = output
        self.world = world
    }

    /// Locks, unlocks or holds this process's view; every read waiting for the user re-reads the new state.
    func set(_ lock: KeychainLockState) {
        wakeReaders(setting: lock)
    }

    /// Lets every read waiting for the user go once this keychain's crash world is dead (a dead process's dialog goes
    /// with it): each one then answers "not available", and its lane ends. A read that starts later finds the world dead
    /// under the same lock, so none is left waiting.
    func releaseReadsOfDeadWorld() {
        wakeReaders()
    }

    /// Detach the waiters under the lock and signal them after releasing it.
    private func wakeReaders(setting lock: KeychainLockState? = nil) {
        let released = state.withLock { view in
            if let lock { view.lock = lock }
            let waiting = view.waiting
            view.waiting = []
            return waiting
        }
        for read in released {
            read.signal()
        }
    }

    /// Reads, waiting while the view waits for the user.
    func read(_ item: KeychainItemName) -> KeychainRead {
        while true {
            let gate = DispatchSemaphore(value: 0)
            let world = world
            let turn = state.withLock { view -> ReadTurn in
                if let world, world.life != .alive {
                    return .worldDead
                }
                if case .awaitingUser = view.lock {
                    view.waiting.append(gate)
                }
                return .view(view.lock)
            }
            switch turn {
            case .worldDead:
                return .failed(.notAvailable)
            case .view(.unlocked):
                return items.read(item)
            case .view(.locked):
                return .failed(.interactionNotAllowed)
            case .view(.awaitingUser):
                output.event("keychain", JSONObject(members: [JSONObject.Member(key: "waiting", value: .string(item.account))]))
                gate.wait()
            }
        }
    }

    /// Refuse duplicate names even when the two writers are different hosts.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        mutate { items.add(item, value: value) }
    }

    /// An absent item stays absent.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        mutate { items.update(item, value: value) }
    }

    /// Remove from the shared run if this host can write.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        mutate { items.delete(item) }
    }

    /// Seed a run, replacing any previous value.
    func place(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        mutate { items.place(item, value: value) }
    }

    /// Only reads can bring up the simulated permission prompt.
    private func mutate(_ write: () -> KeychainStatus) -> KeychainStatus {
        switch state.withLock({ $0.lock }) {
        case .unlocked, .awaitingUser: write()
        case .locked: .interactionNotAllowed
        }
    }
}

/// Whether a host's view of the shared keychain answers.
enum KeychainLockState: Sendable, Equatable {
    /// Answers.
    case unlocked
    /// Answers `errSecInteractionNotAllowed`, like a locked login keychain.
    case locked
    /// Reads wait, like a login keychain whose access dialog waits for the user; writes answer.
    case awaitingUser
}

/// A host's view of the keychain: its state and the reads waiting for the user to answer.
private struct KeychainView: Sendable {
    /// The state.
    var lock: KeychainLockState
    /// One gate per waiting read, signalled when the state changes.
    var waiting: [DispatchSemaphore]
}

/// What a read finds when it looks at its view.
private enum ReadTurn {
    /// The keychain's crash world is dead: the read answers "not available".
    case worldDead
    /// The view's state.
    case view(KeychainLockState)
}
