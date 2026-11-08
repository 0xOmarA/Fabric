package import FabricCore
package import FabricRuntime

/// The notification response router's account access before the process is composed (PN 1.8.7).
///
/// Both roles install the router as the notification center's delegate before `finishLaunching`, and a click that
/// launched the app can be delivered right then, while the registry and the runtime are still being opened. The router
/// is therefore built over this stand-in: a submit or a read waits until `resolve(_:)` hands over the runtime's
/// `ProcessAccounts`, and answers `unavailable` (the router then opens the UI on the destination instead) if the
/// composition failed. A response is never dropped and never handled against a half-opened process.
///
/// ```swift
/// let deferred = DeferredAccounts()
/// let router = NotificationResponseRouter(routing: .ui(queue), resolver: StoreDestinationResolver(readers: deferred), submitters: deferred)
/// await deferred.resolve(runtime.accounts)
/// ```
package actor DeferredAccounts: ResponseSubmitters, AccountReaders {
    /// Whether the accounts are known yet.
    private var state = DeferredState.waiting([])

    /// Accounts that are not known yet.
    package init() {}

    /// The process is composed: every waiting and later call goes to `accounts`.
    package func resolve(_ accounts: ProcessAccounts) {
        finish(.accounts(accounts))
    }

    /// The process could not be composed: every waiting and later call answers `unavailable`.
    package func fail() {
        finish(.unavailable)
    }

    /// `account`'s submitter, once the process is composed.
    package func submitter(for account: AccountKey) async -> SubmitterLookup {
        switch await outcome() {
        case .accounts(let accounts): await accounts.submitter(for: account)
        case .unavailable: .unavailable
        }
    }

    /// `account`'s readers, once the process is composed.
    package func readers(for account: AccountKey) async -> ReaderLookup {
        switch await outcome() {
        case .accounts(let accounts): await accounts.readers(for: account)
        case .unavailable: .unavailable
        }
    }

    /// The outcome, waiting for it while the process is being composed.
    private func outcome() async -> DeferredOutcome {
        switch state {
        case .known(let outcome):
            return outcome
        case .waiting(let waiters):
            return await TrackedContinuation.wait { (resumer: TrackedResumer<DeferredOutcome, Never>) in
                state = .waiting(waiters + [resumer])
            }
        }
    }

    /// Records `outcome` and wakes every waiter; later calls change nothing.
    private func finish(_ outcome: DeferredOutcome) {
        guard case .waiting(let waiters) = state else {
            return
        }
        state = .known(outcome)
        for waiter in waiters {
            _ = waiter.resume(returning: outcome)
        }
    }
}

/// Whether the process's accounts are known.
private enum DeferredState {
    /// Not yet; these calls wait, each a tracked wait the composition's `resolve` or `fail` ends (backbone 3.7).
    case waiting([TrackedResumer<DeferredOutcome, Never>])
    /// Known.
    case known(DeferredOutcome)
}

/// How the composition ended for the router.
private enum DeferredOutcome: Sendable {
    /// The runtime's account access.
    case accounts(ProcessAccounts)
    /// The composition failed.
    case unavailable
}
