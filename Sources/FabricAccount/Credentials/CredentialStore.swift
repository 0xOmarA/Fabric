package import FabricAPI
package import FabricCore
package import FabricStore

/// The `CredentialSource` of every process (EI 1.10): tokens are read from the account store's sealed
/// `credentials` row, keyed by `CredentialGeneration`, and only the owner refreshes.
///
/// Credentials live and die with the store (Law 10), so the store answers for them: a sealing key that is not
/// available makes the read `unavailable`, never "signed out" (C56, C99), and the registry stage decides
/// whether the account is signed in at all. A rejected token whose generation is already replaced is answered
/// with the newer generation and no refresh; otherwise the owner's refresher runs once (single flight lives
/// in the refresher, PLAN W4.3), and a non-owner asks the owner through a command and waits for the
/// generation change, which `generationChanges(_:)` delivers.
///
/// `generationChanges(_:)` announces only what happens after the subscription: a newly committed generation,
/// and the current generation once more when credentials that read `unavailable` become readable at the same
/// generation (the account is attached, or its sealing key is published again after a locked keychain). An
/// unlock commits nothing, so without the second signal a request waiting for a token would never resume; and a
/// replay of the last generation would wake such a request at once into another `unavailable` read, a busy loop
/// for as long as the keychain stays locked. The runtime therefore runs `follow(_:feed:)` and
/// `follow(_:sealingKey:)` for as long as the account is attached.
///
/// ```swift
/// let credentials = CredentialStore(registry: registry)
/// await credentials.attach(account, readers: readers, route: .nonOwner(commandSubmitter))
/// // in the account runtime's task group, until detach, subscribed before the lease's first request:
/// let commits = feed.subscribeToEveryCommit()
/// group.addTask { await credentials.follow(account, commits: commits) }
/// group.addTask { await credentials.follow(account, sealingKey: custodian.sealingKey(for: account)) }
/// let coordinator = RequestCoordinator(credentials: credentials, ...)
/// ```
package actor CredentialStore: CredentialSource {
    /// The registry, for the account's stage.
    private let registry: AccountRegistry
    /// The accounts whose stores are open in this process.
    private var attached: [AccountKey: AttachedAccount] = [:]
    /// What each account's reads found, and the streams that follow it.
    private nonisolated let generations = GenerationBroadcast()
    /// The generation of each account's last rejected token whose recovery was to wait for the owner's refresh.
    private var ownerWaits: [AccountKey: CredentialGeneration] = [:]

    /// A store over `registry`.
    package init(registry: AccountRegistry) {
        self.registry = registry
    }

    /// Makes `account`'s credentials readable from `readers` (built with its `AccountSealingKey`), refreshed
    /// along `route`. The runtime attaches after the custody check and re-attaches on every ownership change.
    package func attach(_ account: AccountKey, readers: ReaderPool, route: RefreshRoute) async {
        attached[account] = AttachedAccount(readers: readers, route: route)
        await credentialsMayHaveChanged(account)
    }

    /// Makes `account`'s credentials readable from `readers` for the authenticated reads any process may make (agent
    /// access 6.2, BB 3.4) when no runtime of this process attached them: a process that does not own the account
    /// never refreshes, so the route asks nothing and a rejected token waits for the owner's refresh. An attachment
    /// already present (the owner's, with its refresher) is kept, so this never replaces an owner's route; the owner's
    /// own `attach` replaces this one.
    package func attachForReads(_ account: AccountKey, readers: ReaderPool, route: RefreshRoute) async {
        guard attached[account] == nil else {
            return
        }
        await attach(account, readers: readers, route: route)
    }

    /// Forgets `account` (its runtime was torn down); reads answer `unavailable` until it is attached again, and
    /// the next attach announces the generation it reads.
    package func detach(_ account: AccountKey) {
        attached.removeValue(forKey: account)
        ownerWaits.removeValue(forKey: account)
        generations.record(.unreadable, for: account, readStarted: generations.startRead())
    }

    /// The credentials the account can use now. An account whose store is not attached in this process (its
    /// custody check has not passed yet) reads as `unavailable(.interactionRequired)`, never as signed out.
    package func current(for account: AccountKey) async -> CredentialRead {
        if case .signedOut(let reason) = await signInState(of: account) {
            return .notSignedIn(reason)
        }
        guard let readers = attached[account]?.readers else {
            generations.record(.unreadable, for: account, readStarted: generations.startRead())
            return .unavailable(.interactionRequired)
        }
        switch await readRecorded(account, in: readers) {
        case .token(let token, let generation, let access): return .token(token, generation, access)
        case .notWritten: return .notSignedIn(.creating)
        case .failed(let failure): return Self.read(after: failure)
        }
    }

    /// The credentials a request carries now (EI 1.10): the owner's refresher first refreshes a token the account's
    /// clock shows past its whole lifetime (`TokenRefresher.refreshIfExpired(_:)`), so after a wake, a clock that moved
    /// or a refresh that came late the refresh is the first request and every request joins it. A refresh that failed,
    /// or a pause after one, leaves the stored token to be sent: its rejection then follows the usual recovery. A
    /// non-owner never refreshes and reads as `current(for:)`.
    package func usable(for account: AccountKey) async -> CredentialRead {
        let read = await current(for: account)
        guard case .token(_, let generation, _) = read, case .owner(let refresher) = attached[account]?.route else {
            return read
        }
        switch await refresher.refreshIfExpired(generation) {
        case .usable, .attempted(.retryLater), .attempted(.ownershipLost):
            return read
        case .attempted(.refreshed), .attempted(.ended):
            return await current(for: account)
        }
    }

    /// Reports a rejected token and returns what to do: a newer generation means retry at once; the owner
    /// refreshes; a non-owner asks the owner and waits for the generation change. A rejection answered with
    /// `waitForOwner` is kept for `awaitsOwnerRefresh(of:)`.
    package func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        let recovery = await recovery(after: rejection)
        if case .waitForOwner = recovery {
            ownerWaits[rejection.account] = max(ownerWaits[rejection.account] ?? rejection.generation, rejection.generation)
        }
        return recovery
    }

    /// Whether a request of this process whose token the server rejected still waits for the owner's refresh (agent
    /// access 6.2): the last rejection was answered `waitForOwner`, and a read of the store now finds no generation newer
    /// than the rejected one. The read announces a newer generation to the requests that wait for it, as any read does,
    /// and a newer generation ends the wait it answers.
    package func awaitsOwnerRefresh(of account: AccountKey) async -> Bool {
        guard ownerWaits[account] != nil else {
            return false
        }
        guard let readers = attached[account]?.readers, case .token(_, let generation, _) = await readRecorded(account, in: readers) else {
            return true
        }
        guard let rejected = ownerWaits[account] else {
            return false
        }
        if generation > rejected {
            ownerWaits[account] = nil
            return false
        }
        return true
    }

    /// The owner's refresher learns that the token a refusal led to was accepted (`CredentialSource`).
    package func resentTokenAccepted(_ account: AccountKey, generation: CredentialGeneration) async {
        guard case .owner(let refresher) = attached[account]?.route else {
            return
        }
        await refresher.accepted(generation)
    }

    /// What follows `rejection`, before it is kept.
    private func recovery(after rejection: TokenRejection) async -> CredentialRecovery {
        switch await signInState(of: rejection.account) {
        case .signedOut(.softLoggedOut): return .softLoggedOut
        case .signedOut(.retired): return .deviceRevoked
        case .signedOut: return .waitForOwner
        case .signedIn: break
        }
        guard let account = attached[rejection.account] else {
            return .waitForOwner
        }
        switch await readRecorded(rejection.account, in: account.readers) {
        case .token(_, let generation, _) where generation > rejection.generation:
            return .retry(with: generation)
        case .token, .notWritten, .failed:
            break
        }
        switch account.route {
        case .owner(let refresher):
            return await refresher.refresh(after: rejection)
        case .nonOwner(let requester):
            await requester.requestRefresh(for: rejection.account)
            return .waitForOwner
        }
    }

    /// The account's credential changes after this call: each newly committed generation, and the current one
    /// again when the credentials become readable after reading `unavailable`. Nothing seen before the call is
    /// replayed, so a caller subscribes first and then reads `current(for:)`.
    package nonisolated func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        generations.subscribe(account)
    }

    /// The live streams of `generationChanges(account)` (tests and diagnostics).
    package nonisolated func generationFollowerCount(of account: AccountKey) -> Int {
        generations.followerCount(of: account)
    }

    /// Re-reads the credentials of `account` and announces the generation when it changed or became readable
    /// again: called after a commit of the store (by this process's owner, or seen from another process by the
    /// commit watcher), on attach and when the sealing key is published again.
    package func credentialsMayHaveChanged(_ account: AccountKey) async {
        guard let readers = attached[account]?.readers else {
            return
        }
        _ = await readRecorded(account, in: readers)
    }

    /// Re-reads the account's generation after every commit `commits` brings until the calling task is cancelled.
    /// `commits` is the feed's subscription to every commit, taken before the call (when the lease builds its helpers),
    /// so no commit between then and this task's start is missed.
    package func follow(_ account: AccountKey, commits: ChangeSubscription) async {
        for await _ in commits.wakeups {
            _ = commits.drain()
            await credentialsMayHaveChanged(account)
        }
    }

    /// Re-reads the account's credentials each time `sealingKey` (the provider its readers were built with)
    /// becomes available again, until the calling task is cancelled: an unlock makes the same generation readable
    /// without a commit, and only this re-read announces it to the requests waiting through `unavailable`. It
    /// re-reads once right after subscribing, so a key published before the subscription is not missed.
    package func follow(_ account: AccountKey, sealingKey: AccountSealingKey) async {
        let changes = sealingKey.availabilityChanges()
        await credentialsMayHaveChanged(account)
        for await change in changes {
            switch change {
            case .available: await credentialsMayHaveChanged(account)
            case .unavailable: continue
            }
        }
    }

    /// Reads the stored credentials through `readers` and records what the read found, so a generation that is
    /// new or readable again is announced to the account's followers.
    private func readRecorded(_ account: AccountKey, in readers: ReaderPool) async -> StoredCredentials {
        let started = generations.startRead()
        let stored = await Self.stored(in: readers)
        generations.record(stored.sighting, for: account, readStarted: started)
        return stored
    }

    /// Whether the registry shows the account signed in. An account the registry no longer names finished its
    /// logout journal, the only path that removes a row with tokens. A registry that cannot be read signs no one
    /// out: the store answers instead.
    private func signInState(of account: AccountKey) async -> SignInState {
        let lookup: RegistryLookup
        do {
            lookup = try await registry.account(account)
        } catch {
            return .signedIn
        }
        switch lookup {
        case .confirmedAbsent: return .signedOut(.loggingOut)
        case .found(let row):
            switch row.stage {
            case .active: return .signedIn
            case .creating: return .signedOut(.creating)
            case .softLoggedOut: return .signedOut(.softLoggedOut)
            case .retired: return .signedOut(.retired)
            case .loggingOut: return .signedOut(.loggingOut)
            case .unknown: return .signedOut(.unrecognizedStage)
            }
        }
    }

    /// The stored access token and generation, through one snapshot.
    private static func stored(in readers: ReaderPool) async -> StoredCredentials {
        do throws(StoreFailure) {
            return try await readers.read { snapshot throws(StoreFailure) -> StoredCredentials in
                guard let row = try snapshot.query(CredentialsQuery.current, NoBindings()).first else {
                    return .notWritten
                }
                let token = try snapshot.unseal(
                    row.accessToken, column: AccountSealedColumns.accessToken, rowKey: AccountSealedColumns.credentialsRowKey)
                return .token(AccessToken(String(decoding: token, as: UTF8.self)), row.generation, row.access)
            }.value
        } catch {
            return .failed(error)
        }
    }

    /// The read a storage failure leaves: a missing key is the keychain's unavailability; any other failure
    /// is the store's own unavailability with its backbone 5.2 class, so requests wait instead of signing the
    /// user out and the reason says which storage problem holds the token. The account store is salvaged
    /// read-only, so its corruption is fatal. A store failure carries no OS status and is never reported as
    /// `transient(code:)` (backbone 10.5 change record, `Unavailability.storeFailed`).
    private static func read(after failure: StoreFailure) -> CredentialRead {
        switch failure {
        case .sealingKeyUnavailable(let reason): .unavailable(reason)
        case .io, .busy, .corruptProjection: .unavailable(.storeFailed(.transient))
        case .diskFull: .unavailable(.storeFailed(.full))
        case .corrupt, .schemaTooNew: .unavailable(.storeFailed(.fatal))
        case .fenced: .unavailable(.storeFailed(.ownershipLost))
        case .positionMoved, .corruptRow, .constraint, .projectionOrder: .unavailable(.storeFailed(.localFault))
        }
    }
}

/// How a rejected token is refreshed in this process.
package enum RefreshRoute: Sendable {
    /// This process owns the account; its refresher (`TokenRefresher`, owner-only) refreshes.
    case owner(any CredentialRefreshing)
    /// Another process owns the account; it is asked to refresh now (the `refreshCredentials` command).
    case nonOwner(any RefreshRequesting)
}

/// The owner's refresher as the credential store sees it (implemented by `TokenRefresher`, PLAN W4.3).
package protocol CredentialRefreshing: Sendable {
    /// Re-reads, refreshes once if still needed, commits the new pair and says what the caller does next.
    func refresh(after rejection: TokenRejection) async -> CredentialRecovery
    /// A request resent with `generation` after a rejection was accepted.
    func accepted(_ generation: CredentialGeneration) async
    /// Refreshes before a request carries `generation` when it is known to be past its lifetime.
    func refreshIfExpired(_ generation: CredentialGeneration) async -> ExpiryCheck
}

extension CredentialRefreshing {
    /// A refresher that keeps no refusal history takes nothing from an accepted resend.
    package func accepted(_ generation: CredentialGeneration) async {}

    /// A refresher that keeps no schedule finds every token usable.
    package func refreshIfExpired(_ generation: CredentialGeneration) async -> ExpiryCheck {
        .usable
    }
}

/// A non-owner's way to ask the owner for a refresh (submits the `refreshCredentials` command, EI 1.10).
package protocol RefreshRequesting: Sendable {
    /// Asks the owner of `account` to refresh now instead of at its next long-poll failure.
    func requestRefresh(for account: AccountKey) async
}

/// An attached account.
private struct AttachedAccount: Sendable {
    /// Readers of its store.
    let readers: ReaderPool
    /// How its refreshes happen.
    let route: RefreshRoute
}

/// Whether the registry shows an account signed in.
private enum SignInState {
    /// `active`.
    case signedIn
    /// Any other stage, as the transport sees it.
    case signedOut(SignedOutReason)
}

/// What the `credentials` row held.
private enum StoredCredentials: Sendable {
    /// The access token, its generation and its access.
    case token(AccessToken, CredentialGeneration, TokenAccess)
    /// No row yet: login has not stored tokens.
    case notWritten
    /// The read failed.
    case failed(StoreFailure)

    /// What the read tells the followers: a token is readable at its generation, anything else is not.
    var sighting: CredentialSighting {
        switch self {
        case .token(_, let generation, _): .readable(generation)
        case .notWritten, .failed: .unreadable
        }
    }
}

/// The `credentials` columns the transport needs.
private struct CredentialsRow: SQLRowDecodable, Sendable {
    /// The generation.
    let generation: CredentialGeneration
    /// The sealed access token.
    let accessToken: SealedBlob
    /// The token's access; a code this build does not know reads as a guest's (EI 1.36).
    let access: TokenAccess

    /// Decodes `generation, access_token, access`; a negative generation is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawGeneration = try row.int64(0)
        accessToken = try row.sealed(1)
        access = TokenAccessCode.access(of: try row.int64(2))
        guard let generation = try? CredentialGeneration(rawGeneration) else {
            throw row.failure(0, .outOfRange)
        }
        self.generation = generation
    }
}

/// Reads the token and generation.
private enum CredentialsQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The decoded columns.
    typealias Row = CredentialsRow

    /// The SQL.
    var sql: StaticString { "SELECT generation, access_token, access FROM credentials WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}
