import FabricAccount
import FabricCore
import FabricRuntime
import Synchronization

/// Makes the process runtime's reads of the account set fail on demand (C15, CR-W9-17): the registry's own file cannot
/// be made busy for one connection while the process holds it open in WAL mode, so a unit wires this source over its
/// real registry, which answers every read the faults let through.
final class AccountSetFaults: Sendable {
    /// Whether reads fail, and how many started.
    private let state = Mutex(AccountSetFaultState())
    /// Woken when a read starts.
    private let started = WakeSignal()

    /// Faults that let every read through.
    init() {}

    /// The reads started so far.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// Every later read fails with `failure` until `pass()`.
    func fail(with failure: RegistryFailure) {
        state.withLock { $0.fault = .failing(failure) }
    }

    /// Every later read reaches the registry.
    func pass() {
        state.withLock { $0.fault = .passing }
    }

    /// Returns once at least `count` reads started.
    func waitForReads(_ count: Int) async {
        while reads < count {
            let generation = started.generation
            if reads >= count {
                return
            }
            await started.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
    }

    /// The source the runtime reads through, over `registry`.
    func source(over registry: AccountRegistry) -> any AccountSetSource {
        FaultedAccountSet(registry: registry, faults: self)
    }

    /// Counts a read that starts and returns the fault it meets.
    fileprivate func begin() -> AccountSetFault {
        let fault = state.withLock { state -> AccountSetFault in
            state.reads += 1
            return state.fault
        }
        started.notify()
        return fault
    }
}

/// The registry's account set behind `AccountSetFaults`.
private struct FaultedAccountSet: AccountSetSource {
    /// The real registry.
    let registry: AccountRegistry
    /// The faults.
    let faults: AccountSetFaults

    /// The registry's accounts, or the armed failure.
    func accounts() async throws(RegistryFailure) -> [RegisteredAccount] {
        switch faults.begin() {
        case .passing: return try await registry.accounts()
        case .failing(let failure): throw failure
        }
    }
}

/// What a read meets.
private enum AccountSetFault: Sendable {
    /// The registry answers.
    case passing
    /// The read fails with this.
    case failing(RegistryFailure)
}

/// The faults' mutable state.
private struct AccountSetFaultState: Sendable {
    /// What the next read meets.
    var fault = AccountSetFault.passing
    /// The reads started.
    var reads = 0
}
