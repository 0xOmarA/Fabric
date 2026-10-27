package import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricStore
internal import Synchronization

/// The production `SessionFactsSource`: the account registry for the stage, EI's `CredentialSource` for the
/// credential read, and a `RestrictionBoard` for restrictions the network layer reported (ES 1.4.2, 5.2).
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
            return .registered(
                SessionFacts(stage: row.stage, credentials: CredentialFact(read), restriction: restrictions.restriction(of: account)))
        }
    }

    /// EI's credential changes of `account`.
    package func credentialChanges(of account: AccountKey) -> AsyncStream<CredentialGeneration> {
        credentials.generationChanges(account)
    }

    /// The process signals.
    package func processSignals() -> AsyncStream<ProcessSignal> {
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

/// The restrictions the network layer reported per account (`M_USER_LOCKED`, `M_USER_SUSPENDED`), which the
/// session state renders as `restricted` until the restriction is proven lifted.
///
/// The app's composition root reports from the coordinator's classified failures; nothing is persisted, because a
/// restriction is re-learned at the next request after a relaunch. The runtime's `AccountRestrictionWatch` signals
/// both ends (CR-W0-17, CR-W0-18): `restricted` when a request is refused, `lifted` when a locked account answers a
/// request begun after the lock, or when a suspended account's request of a kind the suspension refused is answered
/// (the owner's probe, the user's retry or the same action done again). A suspension must be cleared only by that
/// `lifted`, never by a request that merely succeeds: a suspended account's `/sync` and reads keep succeeding.
nonisolated package final class RestrictionBoard: Sendable {
    /// The reported restrictions.
    private let reported = Mutex<[AccountKey: AccountRestriction]>([:])

    /// An empty board.
    package init() {}

    /// What is known about `account`.
    package func restriction(of account: AccountKey) -> RestrictionFact {
        reported.withLock { $0[account] }.map(RestrictionFact.restricted) ?? .unrestricted
    }

    /// Records that the server answered `account`'s request with `restriction`.
    package func report(_ restriction: AccountRestriction, for account: AccountKey) {
        reported.withLock { $0[account] = restriction }
    }

    /// Records that `account`'s restriction was proven lifted (`AccountRestrictionSignal.lifted`).
    package func clear(_ account: AccountKey) {
        _ = reported.withLock { $0.removeValue(forKey: account) }
    }
}
