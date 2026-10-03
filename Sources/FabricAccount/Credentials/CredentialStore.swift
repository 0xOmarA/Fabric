package import FabricAPI
package import FabricCore
package import FabricStore
internal import Synchronization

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
/// ```swift
/// let credentials = CredentialStore(registry: registry)
/// await credentials.attach(account, readers: readers, route: .nonOwner(commandSubmitter))
/// let coordinator = RequestCoordinator(credentials: credentials, ...)
/// ```
package actor CredentialStore: CredentialSource {
    /// The registry, for the account's stage.
    private let registry: AccountRegistry
    /// The accounts whose stores are open in this process.
    private var attached: [AccountKey: AttachedAccount] = [:]
    /// The generation each account was last seen at, and the streams that follow it.
    private nonisolated let generations = GenerationBroadcast()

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

    /// Forgets `account` (its runtime was torn down); reads answer `unavailable` until it is attached again.
    package func detach(_ account: AccountKey) {
        attached.removeValue(forKey: account)
    }

    /// The credentials the account can use now. An account whose store is not attached in this process (its
    /// custody check has not passed yet) reads as `unavailable(.interactionRequired)`, never as signed out.
    package func current(for account: AccountKey) async -> CredentialRead {
        if case .signedOut(let reason) = await signInState(of: account) {
            return .notSignedIn(reason)
        }
        guard let readers = attached[account]?.readers else {
            return .unavailable(.interactionRequired)
        }
        switch await Self.stored(in: readers) {
        case .token(let token, let generation): return .token(token, generation)
        case .notWritten: return .notSignedIn(.creating)
        case .failed(let failure): return Self.read(after: failure)
        }
    }

    /// Reports a rejected token and returns what to do: a newer generation means retry at once; the owner
    /// refreshes; a non-owner asks the owner and waits for the generation change.
    package func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        switch await signInState(of: rejection.account) {
        case .signedOut(.softLoggedOut): return .softLoggedOut
        case .signedOut(.retired): return .deviceRevoked
        case .signedOut: return .waitForOwner
        case .signedIn: break
        }
        guard let account = attached[rejection.account] else {
            return .waitForOwner
        }
        switch await Self.stored(in: account.readers) {
        case .token(_, let generation) where generation > rejection.generation:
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

    /// The generations of the account's credentials as they change, starting with the one last seen.
    package nonisolated func generationChanges(_ account: AccountKey) -> AsyncStream<CredentialGeneration> {
        generations.subscribe(account)
    }

    /// Re-reads the generation of `account` and announces it when it changed: called after a commit of the
    /// store (by this process's owner, or seen from another process by the commit watcher).
    package func credentialsMayHaveChanged(_ account: AccountKey) async {
        guard let readers = attached[account]?.readers,
            case .token(_, let generation) = await Self.stored(in: readers)
        else {
            return
        }
        generations.observe(generation, for: account)
    }

    /// Re-reads the account's generation after every commit of `feed` until the calling task is cancelled.
    package func follow(_ account: AccountKey, feed: ChangeFeed) async {
        let subscription = feed.subscribeToEveryCommit()
        for await _ in subscription.wakeups {
            _ = subscription.drain()
            await credentialsMayHaveChanged(account)
        }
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
                return .token(AccessToken(String(decoding: token, as: UTF8.self)), row.generation)
            }.value
        } catch {
            return .failed(error)
        }
    }

    /// The read a storage failure leaves: a missing key is the keychain's unavailability; any other failure is
    /// reported as transient with SQLite's result code, so requests wait instead of signing the user out.
    private static func read(after failure: StoreFailure) -> CredentialRead {
        switch failure {
        case .sealingKeyUnavailable(let reason): .unavailable(reason)
        case .io(let code): .unavailable(.transient(code: code))
        case .busy: .unavailable(.transient(code: sqliteBusy))
        case .diskFull: .unavailable(.transient(code: sqliteFull))
        case .corrupt, .corruptRow, .corruptProjection: .unavailable(.transient(code: sqliteCorrupt))
        case .fenced, .positionMoved, .schemaTooNew, .constraint, .projectionOrder: .unavailable(.transient(code: sqliteError))
        }
    }

    /// `SQLITE_ERROR`.
    private static let sqliteError: Int32 = 1
    /// `SQLITE_BUSY`.
    private static let sqliteBusy: Int32 = 5
    /// `SQLITE_CORRUPT`.
    private static let sqliteCorrupt: Int32 = 11
    /// `SQLITE_FULL`.
    private static let sqliteFull: Int32 = 13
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
    /// The access token and its generation.
    case token(AccessToken, CredentialGeneration)
    /// No row yet: login has not stored tokens.
    case notWritten
    /// The read failed.
    case failed(StoreFailure)
}

/// The `credentials` columns the transport needs.
private struct CredentialsRow: SQLRowDecodable, Sendable {
    /// The generation.
    let generation: CredentialGeneration
    /// The sealed access token.
    let accessToken: SealedBlob

    /// Decodes `generation, access_token`; a negative generation is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawGeneration = try row.int64(0)
        accessToken = try row.sealed(1)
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
    var sql: StaticString { "SELECT generation, access_token FROM credentials WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// The last generation seen per account and the streams following it.
private final class GenerationBroadcast: Sendable {
    /// The state behind a lock.
    private let state = Mutex(GenerationTable())

    /// No accounts yet.
    init() {}

    /// A stream of `account`'s generations, starting with the last one seen.
    func subscribe(_ account: AccountKey) -> AsyncStream<CredentialGeneration> {
        let (stream, continuation) = AsyncStream<CredentialGeneration>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let known = state.withLock { table -> CredentialGeneration? in
            table.next += 1
            table.followers[account, default: [:]][table.next] = continuation
            let number = table.next
            continuation.onTermination = { [weak self] _ in
                self?.remove(number, of: account)
            }
            return table.last[account]
        }
        if let known {
            continuation.yield(known)
        }
        return stream
    }

    /// Records `generation` for `account` and announces it when it differs from the last one.
    func observe(_ generation: CredentialGeneration, for account: AccountKey) {
        let followers = state.withLock { table -> [AsyncStream<CredentialGeneration>.Continuation] in
            guard table.last[account] != generation else {
                return []
            }
            table.last[account] = generation
            return Array(table.followers[account, default: [:]].values)
        }
        followers.forEach { $0.yield(generation) }
    }

    /// Forgets one stream.
    private func remove(_ number: Int, of account: AccountKey) {
        state.withLock { table in
            _ = table.followers[account]?.removeValue(forKey: number)
        }
    }
}

/// The table of `GenerationBroadcast`.
private struct GenerationTable {
    /// The last generation seen per account.
    var last: [AccountKey: CredentialGeneration] = [:]
    /// The streams per account, by number.
    var followers: [AccountKey: [Int: AsyncStream<CredentialGeneration>.Continuation]] = [:]
    /// The last number handed out.
    var next = 0
}
