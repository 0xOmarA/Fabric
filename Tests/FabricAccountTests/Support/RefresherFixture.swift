import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation

/// An account store with a `credentials` row as a sign-in left it (legacy API, refresh token `refresh-0`, a 120 s
/// lifetime issued at server time 1,000,000 ms), an `active` registry row, a scripted sender, a manual time source and
/// a refresher over all of it: the starting point of the refresher unit tests.
///
/// The refresher does not take part in custody, so the store is sealed with a `FixedKey`: no Keychain, no binding row
/// and no custody check stands between the fixture and its first write, and the store is a clone of the process's
/// template. The manual time source is the refresher's and the estimate's alone.
struct RefresherFixture {
    /// The data root.
    let paths: FabricPaths
    /// The account.
    let account: AccountKey
    /// The store.
    let store: StoreLocation
    /// The modules of the store.
    let modules: SchemaModuleSet
    /// The registry, opened as the app.
    let registry: AccountRegistry
    /// The scripted coordinator.
    let sender: ScriptedSender
    /// The clocks of the refresher and the estimate.
    let time: ManualTimeSource
    /// This process's estimate of the homeserver clock.
    let estimate: ServerClockEstimate
    /// The writer the refresher was started over.
    let writer: FencedWriter
    /// The refresher under test.
    let refresher: TokenRefresher
    /// This process's book of the pairs it received without a schedule on the homeserver's clock.
    let arrivals: TokenArrivals

    /// The fixture with a row holding `state` and the given API, its pair issued as `pair` says.
    static func make(state: RefreshState = .idle, api: CredentialAPI = .legacy, pair: FixturePair = .dated) async throws -> RefresherFixture {
        let time = ManualTimeSource()
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = StoreLocation(root: paths, account: account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, AccountModule.self])
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let writer = try await Self.writer(of: store, modules: modules)
        let tokens = pair.tokens(arrivedAt: time.timeSource.continuousNow)
        _ = try await writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context) { txn throws(StoreFailure) in
            try CredentialsRecord.create(NewCredentials(api: api, tokens: tokens), in: &txn)
            if case .inFlight = state {
                try txn.execute(InFlightMark.mark, NoBindings(), effect: .bookkeeping)
            }
        }
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordingSignals())
        try await ActiveAccount.register(account, in: registry)
        let sender = ScriptedSender(receipts: time.timeSource)
        let estimate = ServerClockEstimate(time: time.timeSource)
        let arrivals = TokenArrivals()
        arrivals.record(tokens, generation: .initial, for: account)
        let refresher = try await TokenRefresher.start(
            writer: writer, account: account, registry: registry, sender: sender, estimate: estimate, arrivals: arrivals,
            time: time.timeSource)
        return RefresherFixture(
            paths: paths, account: account, store: store, modules: modules, registry: registry, sender: sender, time: time,
            estimate: estimate, writer: writer, refresher: refresher, arrivals: arrivals)
    }

    /// Acquires `store` as the app and builds a writer that seals with the fixed key.
    private static func writer(of store: StoreLocation, modules: SchemaModuleSet) async throws -> FencedWriter {
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        return try FencedWriter(store: store, lease: lease, registry: .empty, sealing: FixedKey(), feed: ChangeFeed())
    }

    /// When the fixture's tokens were issued, on the server's clock.
    static let issuedAt = ServerInstant(milliseconds: 1_000_000)

    /// A refresh answer with `access` and `refresh`, a 120 s lifetime and `date` as its `Date` header.
    static func refreshed(_ access: String, _ refresh: String, date: ServerInstant = ServerInstant(milliseconds: 1_100_000))
        -> ScriptedAnswer
    {
        .value(
            RefreshResponse(accessToken: AccessToken(access), refreshToken: RefreshToken(refresh), expiresInMs: 120_000),
            date: .known(date))
    }

    /// The stored row, read through the writer.
    func row() async throws -> CredentialsSnapshot {
        let lookup = try await writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context) {
            txn throws(StoreFailure) -> CredentialsLookup in
            try CredentialsRecord.read(in: txn)
        }.value
        guard case .found(let row) = lookup else {
            throw FixtureError.storeSetup
        }
        return row
    }

    /// The account's registry row.
    func registryRow() async throws -> RegisteredAccount {
        guard case .found(let row) = try await registry.account(account) else {
            throw FixtureError.registrySetup
        }
        return row
    }

    /// The registry stage of the account.
    func stage() async throws -> AccountStage {
        try await registryRow().stage
    }

    /// A second owner after this one let go, as another process: the writer is released, a new one acquired, and a new
    /// refresher started over the same store with a fresh estimate and an empty book of arrivals.
    func nextOwner() async throws -> NextOwner {
        await writer.release()
        let next = try await Self.writer(of: store, modules: modules)
        let estimate = ServerClockEstimate(time: time.timeSource)
        let refresher = try await TokenRefresher.start(
            writer: next, account: account, registry: registry, sender: sender, estimate: estimate, arrivals: TokenArrivals(),
            time: time.timeSource)
        return NextOwner(writer: next, refresher: refresher, estimate: estimate)
    }
}

/// How a fixture's stored pair was issued: 120 s tokens with a refresh token.
enum FixturePair {
    /// With a `Date` at server time 1,000,000 ms, so the row holds a schedule.
    case dated
    /// Without a `Date`, so the row holds none; this process received the answer when the fixture was made.
    case undatedReceivedHere
    /// Without a `Date`, received by another process.
    case undatedElsewhere
    /// Without a `Date` and without a lifetime, received when the fixture was made.
    case undatedWithoutLifetime

    /// The pair, its answer arriving at `arrivedAt` when this process received it.
    func tokens(arrivedAt: ContinuousClock.Instant) -> IssuedTokens {
        let access = AccessToken("access-0")
        let refresh = RefreshTokenGrant.issued(RefreshToken("refresh-0"))
        let undated = Knowledge<ServerInstant>.unknown(.notReportedByServer)
        return switch self {
        case .dated:
            IssuedTokens(access: access, refresh: refresh, lifetime: .limited(.seconds(120)), issuedAt: .known(RefresherFixture.issuedAt))
        case .undatedReceivedHere:
            IssuedTokens(access: access, refresh: refresh, lifetime: .limited(.seconds(120)), issuedAt: undated, arrival: .received(arrivedAt))
        case .undatedElsewhere:
            IssuedTokens(access: access, refresh: refresh, lifetime: .limited(.seconds(120)), issuedAt: undated, arrival: .elsewhere)
        case .undatedWithoutLifetime:
            IssuedTokens(access: access, refresh: refresh, lifetime: .unstated, issuedAt: undated, arrival: .received(arrivedAt))
        }
    }
}

/// The owner that took over from a fixture's first one.
struct NextOwner {
    /// Its writer.
    let writer: FencedWriter
    /// Its refresher.
    let refresher: TokenRefresher
    /// Its estimate of the homeserver clock, which has seen no `Date` yet.
    let estimate: ServerClockEstimate
}

/// Marks the row in flight, as a refresh that was cut off after its request left.
private enum InFlightMark: StoreStatement {
    /// The one statement.
    case mark

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE credentials SET refresh_state = 2 WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}
