import FabricAccount
import FabricCore
import FabricRuntime
import Synchronization

/// Runs a test's action inside the ownership coordinator's first read of one account's registry row, after the registry
/// answered and before the read returns: what the action does lands while the coordinator's attempt waits on the read,
/// as a quit that comes while the stage check reads the registry. Every read of the account set, and every later row
/// read, goes to the registry as it is.
///
/// ```swift
/// let rowRead = AccountRowReadAction()
/// let unit = try await RuntimeUnit.make(role: .agent, accountSet: .rowRead(rowRead))
/// rowRead.during { await coordinator.yieldAll(.terminating) }
/// ```
final class AccountRowReadAction: Sendable {
    /// The action, the row reads started and whether the action ended.
    private let state = Mutex(RowReadActionState())

    /// No action yet.
    init() {}

    /// The row reads started so far.
    var rowReads: Int {
        state.withLock { $0.rowReads }
    }

    /// Whether the action ran to its end.
    var actionEnded: Bool {
        state.withLock { $0.actionEnded }
    }

    /// Runs `action` inside the first row read, once the registry answered it.
    func during(_ action: @escaping @Sendable () async -> Void) {
        state.withLock { $0.action = action }
    }

    /// The source the runtime reads through, over `registry`.
    func source(over registry: AccountRegistry) -> any AccountSetSource {
        RowReadActionSource(registry: registry, rowRead: self)
    }

    /// Counts a row read that starts; the action when it is the first.
    fileprivate func begin() -> (@Sendable () async -> Void)? {
        state.withLock { state -> (@Sendable () async -> Void)? in
            state.rowReads += 1
            return state.rowReads == 1 ? state.action : nil
        }
    }

    /// Records that the action ended.
    fileprivate func ended() {
        state.withLock { $0.actionEnded = true }
    }
}

/// The registry's account set and rows, with the first row read's action run after the registry answered it.
private struct RowReadActionSource: AccountSetSource {
    /// The real registry.
    let registry: AccountRegistry
    /// The action and the counts.
    let rowRead: AccountRowReadAction

    /// The registry's accounts, as they are.
    func accounts() async throws(RegistryFailure) -> [RegisteredAccount] {
        try await registry.accounts()
    }

    /// The registry's row of `key` as it was when it answered, the action run first when this is the first row read.
    func account(_ key: AccountKey) async throws(RegistryFailure) -> RegistryLookup {
        let action = rowRead.begin()
        let lookup = try await registry.account(key)
        if let action {
            await action()
            rowRead.ended()
        }
        return lookup
    }
}

/// What an `AccountRowReadAction` holds.
private struct RowReadActionState: Sendable {
    /// The action of the first row read.
    var action: (@Sendable () async -> Void)?
    /// The row reads started.
    var rowReads = 0
    /// Whether the action ended.
    var actionEnded = false
}
