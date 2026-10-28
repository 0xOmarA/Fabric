package import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricRuntime
package import FabricStore
internal import Synchronization

/// The production `SessionFactsSource`: the account registry for the stage and the stored lock, EI's `CredentialSource`
/// for the credential read, and the composition's `RestrictionBoard` for the restrictions the process's requests showed
/// (ES 1.4.2, 5.2; CR-W12-72).
///
/// It never reads a token into presentation: the credential read is reduced to `CredentialFact` at once. A
/// registry that cannot be read is reported as such, never as "signed out" (C56).
///
/// ```swift
/// let facts = RegistrySessionFacts(registry: registry, credentials: credentials, signals: signals, restrictions: board)
/// let model = SessionModel(account: key, facts: facts, removal: removal)
/// ```
nonisolated package struct RegistrySessionFacts: SessionFactsSource {
    /// The account registry.
    private let registry: AccountRegistry
    /// EI's credential source.
    private let credentials: any CredentialSource
    /// The process's cross-process signals.
    private let signals: any ProcessSignals
    /// Restrictions the network layer reported.
    private let restrictions: RestrictionBoard

    /// A source over the process's registry, credential store, signals and restriction board.
    package init(registry: AccountRegistry, credentials: any CredentialSource, signals: any ProcessSignals, restrictions: RestrictionBoard) {
        self.registry = registry
        self.credentials = credentials
        self.signals = signals
        self.restrictions = restrictions
    }

    /// The registry row's stage with the credential read and the reported restriction.
    package func lookup(_ account: AccountKey) async -> SessionLookup {
        let lookup: RegistryLookup
        do throws(RegistryFailure) {
            lookup = try await registry.account(account)
        } catch {
            return .registryUnreadable(Self.unavailability(of: error))
        }
        switch lookup {
        case .confirmedAbsent:
            return .notRegistered
        case .found(let row):
            let read = await credentials.current(for: account)
            return .registered(SessionFacts(stage: row.stage, credentials: CredentialFact(read), restriction: await restriction(of: account)))
        }
    }

    /// The board's report of `account`, else the lock the registry stores for it (another process learned it); a lock
    /// that cannot be read is unknown, which reads as unrestricted until the next change.
    private func restriction(of account: AccountKey) async -> RestrictionFact {
        if let reported = restrictions.report(of: account) {
            return reported
        }
        switch try? await registry.lock(of: account) {
        case .some(.locked(let lock)): return .restricted(.locked, reason: lock.reason)
        case .some(.unlocked), .none: return .unrestricted
        }
    }

    /// The board's changes, by account.
    package func restrictionChanges() -> AsyncStream<AccountKey> {
        restrictions.changes()
    }

    /// EI's credential changes of `account`.
    package func credentialChanges(of account: AccountKey) -> TrackedStream<CredentialGeneration> {
        credentials.generationChanges(account)
    }

    /// The process signals.
    package func processSignals() -> TrackedStream<ProcessSignal> {
        signals.incoming()
    }

    /// The storage class of a registry failure; only a store failure has one, every other failure is a write-path
    /// refusal that a read cannot produce and is reported as a local fault.
    private static func unavailability(of failure: RegistryFailure) -> StoreUnavailability {
        guard case .store(let store) = failure else {
            return .localFault
        }
        switch store.failureClass(under: .salvageReadOnly) {
        case .storageTransient: return .transient
        case .storageFull: return .full
        case .storageFatal: return .fatal
        case .ownershipLost: return .ownershipLost
        case .localFault, .connectivity, .outcomeUnknown, .rateLimited, .serverTransient, .protocolViolation, .credentialsRejected,
            .sessionEnded, .needsUser, .permanent:
            return .localFault
        }
    }
}

/// The restrictions the process's requests showed per account (`M_USER_LOCKED`, `M_USER_SUSPENDED`), with the server's
/// reason, which the session state renders as `restricted` until the restriction is proven lifted (ES 1.4.5; DESIGN
/// 3.20.5, 3.20.6; CR-W12-72).
///
/// The app's composition root holds one board, which every `SessionModel` and `AccountHealthBanner` reads through
/// `RegistrySessionFacts`. It starts from the locks the registry stores (`AccountRegistry.locks()`), read before the
/// first frame, so a locked account shows locked from the first frame after a relaunch; then it follows the process's
/// `RestrictionReports`, where every account's `AccountRestrictionWatch` signals both ends (CR-W0-17, CR-W0-18):
/// `restricted` when a request is refused, `lifted` when a locked account answers a request begun after the lock, or
/// when a suspended account's request of a kind the suspension refused is answered (the owner's probe, the user's
/// retry or the same action done again). A suspension is cleared only by that `lifted`, never by a request that merely
/// succeeds: a suspended account's `/sync` and reads keep succeeding. An account the board has no report of reads the
/// registry's stored lock, which is how a lock another process stored reaches this one.
///
/// ```swift
/// let board = RestrictionBoard(stored: try await registry.locks())
/// let signals = environment.restrictions.signals()        // before the runtime runs
/// group.addTask { await board.follow(signals) }
/// ```
nonisolated package final class RestrictionBoard: Sendable {
    /// What this process knows of each account.
    private let reported: Mutex<[AccountKey: RestrictionFact]>
    /// Each account whose fact changed.
    private let changed = RuntimeBroadcast<AccountKey>()

    /// A board that starts from the registry's `stored` locks.
    package init(stored: [AccountKey: AccountLock] = [:]) {
        reported = Mutex(stored.mapValues { RestrictionFact.restricted(.locked, reason: $0.reason) })
    }

    /// What is known about `account`: unrestricted when nothing was reported.
    package func restriction(of account: AccountKey) -> RestrictionFact {
        report(of: account) ?? .unrestricted
    }

    /// What this process reported for `account`, none when it reported nothing.
    package func report(of account: AccountKey) -> RestrictionFact? {
        reported.withLock { $0[account] }
    }

    /// Every account whose fact changes after the call.
    package func changes() -> AsyncStream<AccountKey> {
        changed.subscribe()
    }

    /// Applies one signal of the process's restriction reports.
    package func apply(_ signal: AccountRestrictionSignal) {
        switch signal {
        case .restricted(let account, let restriction, let reason): set(.restricted(restriction, reason: reason), for: account)
        case .lifted(let account): set(.unrestricted, for: account)
        }
    }

    /// Applies every signal of `signals` until the stream ends.
    package func follow(_ signals: AsyncStream<AccountRestrictionSignal>) async {
        for await signal in signals {
            apply(signal)
        }
    }

    /// Records `fact` for `account`, announcing a change.
    private func set(_ fact: RestrictionFact, for account: AccountKey) {
        let before = reported.withLock { reported -> RestrictionFact? in
            defer { reported[account] = fact }
            return reported[account]
        }
        guard before != fact else {
            return
        }
        changed.publish(account)
    }
}
