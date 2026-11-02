import FabricCore
import FabricRuntime
import Synchronization

/// Every ownership state one account went through, recorded from a coordinator's change stream from the moment the
/// recorder was made.
final class OwnershipRecorder: Sendable {
    /// The account.
    let account: AccountKey
    /// The states, in order.
    private let states = RecordedStates()
    /// Woken by each state.
    private let changed = WakeSignal()
    /// The task reading the stream.
    private let reading: Task<Void, Never>

    /// Starts recording `account`'s states on `coordinator`.
    init(_ coordinator: OwnershipCoordinator, account: AccountKey) {
        self.account = account
        let changes = coordinator.stateChanges()
        let states = states
        let changed = changed
        reading = Task {
            for await change in changes where change.account == account {
                states.append(change.state)
                changed.notify()
            }
        }
    }

    /// Stops recording.
    deinit {
        reading.cancel()
    }

    /// The states so far.
    var history: [OwnershipState] {
        states.all
    }

    /// Returns the history once a state matching `predicate` was recorded.
    @discardableResult
    func waitFor(_ predicate: (OwnershipState) -> Bool) async -> [OwnershipState] {
        await waitUntil { $0.contains(where: predicate) }
    }

    /// Returns the history once the account was owned `count` times (each `owning` state counts once).
    @discardableResult
    func waitForOwning(times count: Int) async -> [OwnershipState] {
        await waitUntil { $0.filter(\.isOwning).count >= count }
    }

    /// Returns the history once it satisfies `condition`, read again at each recorded state.
    private func waitUntil(_ condition: ([OwnershipState]) -> Bool) async -> [OwnershipState] {
        while true {
            let generation = changed.generation
            let current = history
            if condition(current) {
                return current
            }
            await changed.wait(since: generation)
            if Task.isCancelled {
                return history
            }
        }
    }

    /// Returns once the account is owned, with the history up to then.
    @discardableResult
    func waitForOwning() async -> [OwnershipState] {
        await waitFor { state in
            if case .owning = state {
                return true
            }
            return false
        }
    }
}

/// The recorded states, shared with the reading task.
private final class RecordedStates: Sendable {
    /// The states, in order.
    private let states = Mutex<[OwnershipState]>([])

    /// None yet.
    init() {}

    /// Every state so far.
    var all: [OwnershipState] {
        states.withLock { $0 }
    }

    /// Records `state`.
    func append(_ state: OwnershipState) {
        states.withLock { $0.append(state) }
    }
}

extension OwnershipState {
    /// Whether this is `owning`.
    var isOwning: Bool {
        if case .owning = self {
            return true
        }
        return false
    }
}
