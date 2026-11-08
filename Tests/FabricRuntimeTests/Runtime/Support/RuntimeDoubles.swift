import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import Foundation
import Synchronization

/// A Keychain in memory with the system's add, update, read and delete semantics, whose updates (and reads) can be held: while
/// held, an update waits on its calling thread (the custodian's item thread) until released, as a slow
/// `SecItemUpdate` does. The writes of one item (adds and updates) can be held the same way.
final class GatedKeychain: KeychainBackend {
    /// The items and the gate.
    private let state = Mutex(GatedKeychainState())
    /// Woken when an update starts waiting at the gate.
    private let blocked = WakeSignal()
    /// Where held updates wait for `open()`.
    private let gateOpened = NSCondition()

    /// An empty, open keychain.
    init() {}

    /// Writes an item as login left it.
    func place(_ item: KeychainItemName, bytes: [UInt8]) {
        state.withLock { $0.items[item] = bytes }
    }

    /// The item's value, if any.
    func value(of item: KeychainItemName) -> [UInt8]? {
        state.withLock { $0.items[item] }
    }

    /// Every item and its value, as the Keychain holds them now (a power-cut test copies them into its image).
    var items: [KeychainItemName: [UInt8]] {
        state.withLock { $0.items }
    }

    /// Holds every later update until `open()`.
    func hold() {
        state.withLock { $0.gate = .held(waiting: 0) }
    }

    /// Lets every held and later update through.
    func open() {
        gateOpened.lock()
        state.withLock { $0.gate = .open }
        gateOpened.broadcast()
        gateOpened.unlock()
    }

    /// Holds every later add and update of `item` until `openWrites(to:)`.
    func holdWrites(to item: KeychainItemName) {
        state.withLock { _ = $0.heldItems.insert(item) }
    }

    /// Lets the held and later writes of `item` through.
    func openWrites(to item: KeychainItemName) {
        gateOpened.lock()
        state.withLock { _ = $0.heldItems.remove(item) }
        gateOpened.broadcast()
        gateOpened.unlock()
    }

    /// Returns once an update waits at the gate.
    func waitForHeldUpdate() async {
        while !isUpdateWaiting {
            let generation = blocked.generation
            if isUpdateWaiting {
                return
            }
            await blocked.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }

    /// Holds every later read until `openReads()`, as a Keychain whose access dialog waits for the user.
    func holdReads() {
        state.withLock { $0.readGate = .held(waiting: 0) }
    }

    /// Lets every held and later read through.
    func openReads() {
        gateOpened.lock()
        state.withLock { $0.readGate = .open }
        gateOpened.broadcast()
        gateOpened.unlock()
    }

    /// Returns once a read waits at the read gate.
    func waitForHeldRead() async {
        while !isReadWaiting {
            let generation = blocked.generation
            if isReadWaiting {
                return
            }
            await blocked.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }

    /// Reads, after waiting while reads are held.
    func read(_ item: KeychainItemName) -> KeychainRead {
        let mustWait = state.withLock { state -> Bool in
            guard case .held(let waiting) = state.readGate else {
                return false
            }
            state.readGate = .held(waiting: waiting + 1)
            return true
        }
        if mustWait {
            blocked.notify()
            gateOpened.lock()
            while case .held = state.withLock({ $0.readGate }) {
                gateOpened.wait()
            }
            gateOpened.unlock()
        }
        return state.withLock { state in state.items[item].map { .found(SecretBytes($0)) } ?? .failed(.itemNotFound) }
    }

    /// Adds without replacing, after waiting while the item's writes are held.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        waitWhileItemHeld(item)
        return state.withLock { state in
            guard state.items[item] == nil else {
                return .duplicateItem
            }
            state.items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Replaces an existing item, after waiting at the gate while it is held.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        let mustWait = state.withLock { state -> Bool in
            guard case .held(let waiting) = state.gate else {
                return false
            }
            state.gate = .held(waiting: waiting + 1)
            return true
        }
        if mustWait {
            blocked.notify()
            gateOpened.lock()
            while case .held = state.withLock({ $0.gate }) {
                gateOpened.wait()
            }
            gateOpened.unlock()
        }
        waitWhileItemHeld(item)
        return state.withLock { state in
            guard state.items[item] != nil else {
                return .itemNotFound
            }
            state.items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Deletes.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        state.withLock { state in state.items.removeValue(forKey: item) == nil ? .itemNotFound : .success }
    }

    /// Returns once a write of an item whose writes are held waits (`holdWrites(to:)`).
    func waitForHeldWrite() async {
        while !isWriteWaiting {
            let generation = blocked.generation
            if isWriteWaiting {
                return
            }
            await blocked.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }

    /// Waits on the calling thread while `item`'s writes are held, counted among the waiting writes meanwhile.
    private func waitWhileItemHeld(_ item: KeychainItemName) {
        let mustWait = state.withLock { state -> Bool in
            guard state.heldItems.contains(item) else {
                return false
            }
            state.heldWritesWaiting += 1
            return true
        }
        guard mustWait else {
            return
        }
        blocked.notify()
        gateOpened.lock()
        while state.withLock({ $0.heldItems.contains(item) }) {
            gateOpened.wait()
        }
        gateOpened.unlock()
        state.withLock { $0.heldWritesWaiting -= 1 }
    }

    /// Whether a write of a held item waits.
    private var isWriteWaiting: Bool {
        state.withLock { $0.heldWritesWaiting > 0 }
    }

    /// Whether a read waits at the read gate.
    private var isReadWaiting: Bool {
        state.withLock { state in
            guard case .held(let waiting) = state.readGate else {
                return false
            }
            return waiting > 0
        }
    }

    /// Whether an update waits at the gate.
    private var isUpdateWaiting: Bool {
        state.withLock { state in
            guard case .held(let waiting) = state.gate else {
                return false
            }
            return waiting > 0
        }
    }
}

/// The state of a `GatedKeychain`.
private struct GatedKeychainState {
    /// Item values.
    var items: [KeychainItemName: [UInt8]] = [:]
    /// Whether updates pass.
    var gate = KeychainGate.open
    /// Whether reads pass.
    var readGate = KeychainGate.open
    /// The items whose adds and updates wait.
    var heldItems: Set<KeychainItemName> = []
    /// How many writes of held items wait now.
    var heldWritesWaiting = 0
}

/// Whether a `GatedKeychain` lets updates (or reads) through.
private enum KeychainGate: Equatable {
    /// They pass.
    case open
    /// They wait; this many started waiting.
    case held(waiting: Int)
}

/// This Mac, with fixed answers.
struct FixedHost: HostIdentitySource {
    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x91, count: 16))
    }

    /// A fixed boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x19, count: 16))
    }
}

/// Input happened a second ago, always.
struct RecentInput: InputIdleSource {
    /// One second.
    func idleNow() -> Duration {
        .seconds(1)
    }
}

/// The platform side of the process signals: records every post, delivers nothing from other processes.
final class RecordedPlatform: ProcessSignals {
    /// The posted signals.
    private let posted = Mutex<[ProcessSignal]>([])

    /// Nothing posted yet.
    init() {}

    /// The signals posted so far.
    var signals: [ProcessSignal] {
        posted.withLock { $0 }
    }

    /// Records `signal`.
    func post(_ signal: ProcessSignal) {
        posted.withLock { $0.append(signal) }
    }

    /// No other process.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}
