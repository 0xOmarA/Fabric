import FabricAccount
import FabricCore
import FabricRuntime
import Synchronization

/// Runs a test's action inside the process runtime's first read of the account set, after the registry answered and
/// before the read returns (BB 2.5): what the action commits lies past the read's snapshot, as a sign-in that commits
/// while the runtime's first read is in flight. Every later read goes to the registry as it is.
///
/// ```swift
/// let firstRead = AccountSetFirstRead()
/// let unit = try await RuntimeUnit.make(accountSet: .firstRead(firstRead))
/// firstRead.during { _ = try await unit.signIn() }
/// ```
final class AccountSetFirstRead: Sendable {
    /// The action, the reads started and what the action left.
    private let state = Mutex(FirstReadState())
    /// Woken when a read starts and when the action ended.
    private let changed = WakeSignal()

    /// No action yet.
    init() {}

    /// The reads started so far.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// The failure the action threw, absent when it has not thrown.
    var failure: String? {
        state.withLock { $0.failure }
    }

    /// Runs `action` inside the first read, once the registry answered it.
    func during(_ action: @escaping @Sendable () async throws -> Void) {
        state.withLock { $0.action = action }
    }

    /// Returns once the action ended (returned or threw).
    func waitForAction() async {
        while true {
            let generation = changed.generation
            if state.withLock({ $0.actionEnded }) || Task.isCancelled {
                return
            }
            await changed.wait(since: generation)
        }
    }

    /// The source the runtime reads through, over `registry`.
    func source(over registry: AccountRegistry) -> any AccountSetSource {
        FirstReadSource(registry: registry, firstRead: self)
    }

    /// Counts a read that starts; the action when it is the first.
    fileprivate func begin() -> (@Sendable () async throws -> Void)? {
        let action = state.withLock { state -> (@Sendable () async throws -> Void)? in
            state.reads += 1
            guard state.reads == 1 else {
                return nil
            }
            return state.action
        }
        changed.notify()
        return action
    }

    /// Records that the action ended, with the failure it threw.
    fileprivate func ended(failure: String?) {
        state.withLock { state in
            state.actionEnded = true
            state.failure = failure
        }
        changed.notify()
    }
}

/// The registry's account set, with the first read's action run after the registry answered it.
private struct FirstReadSource: AccountSetSource {
    /// The real registry.
    let registry: AccountRegistry
    /// The action and the counts.
    let firstRead: AccountSetFirstRead

    /// The registry's accounts as they were when it answered.
    func accounts() async throws(RegistryFailure) -> [RegisteredAccount] {
        let action = firstRead.begin()
        let rows = try await registry.accounts()
        if let action {
            do {
                try await action()
                firstRead.ended(failure: nil)
            } catch {
                firstRead.ended(failure: String(describing: error))
            }
        }
        return rows
    }

    /// The registry's row of `key`, as it is (only the account set's first read runs the action).
    func account(_ key: AccountKey) async throws(RegistryFailure) -> RegistryLookup {
        try await registry.account(key)
    }
}

/// What an `AccountSetFirstRead` holds.
private struct FirstReadState: Sendable {
    /// The action of the first read.
    var action: (@Sendable () async throws -> Void)?
    /// The reads started.
    var reads = 0
    /// Whether the action ended.
    var actionEnded = false
    /// What the action threw.
    var failure: String?
}
