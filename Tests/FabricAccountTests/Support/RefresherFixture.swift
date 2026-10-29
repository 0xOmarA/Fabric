import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestTime
import Foundation

/// A bound, unlocked account store with a `credentials` row as a sign-in left it (legacy API, refresh token
/// `refresh-0`, a 120 s lifetime issued at server time 1,000,000 ms), an `active` registry row, a scripted
/// sender, a manual time source and a refresher over all of it: the starting point of the refresher unit tests. The
/// custodian measures its Keychain deadlines on the same manual time, which the custody check never advances, so
/// the double's answer always arrives within the launch deadline however busy the machine is.
struct RefresherFixture {
    /// The custody fixture underneath.
    let custody: CustodyFixture
    /// The registry.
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

    /// The fixture with a row holding `state` and the given API.
    static func make(state: RefreshState = .idle, api: CredentialAPI = .legacy) async throws -> RefresherFixture {
        let time = ManualTimeSource()
        let custody = try await CustodyFixture.make(time: time.timeSource)
        _ = await custody.custody.check(custody.account, deadline: .launch)
        let writer = try await custody.writer()
        let tokens = IssuedTokens(
            access: AccessToken("access-0"), refresh: .issued(RefreshToken("refresh-0")), lifetime: .limited(.seconds(120)),
            issuedAt: .known(issuedAt))
        _ = try await writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context) { txn throws(StoreFailure) in
            try CredentialsRecord.create(NewCredentials(api: api, tokens: tokens), in: &txn)
            if case .inFlight = state {
                try txn.execute(InFlightMark.mark, NoBindings(), effect: .bookkeeping)
            }
        }
        let registry = try await custody.activeRegistry(as: .app)
        let sender = ScriptedSender()
        let estimate = ServerClockEstimate(time: time.timeSource)
        let refresher = try await TokenRefresher.start(
            writer: writer, account: custody.account, registry: registry, sender: sender, estimate: estimate,
            time: time.timeSource)
        return RefresherFixture(
            custody: custody, registry: registry, sender: sender, time: time, estimate: estimate, writer: writer,
            refresher: refresher)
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

    /// The registry stage of the account.
    func stage() async throws -> AccountStage {
        try await custody.registryRow(registry).stage
    }

    /// A second owner after this one let go: the writer is released, a new one acquired, and a new refresher
    /// started over the same store with a fresh estimate.
    func nextOwner() async throws -> NextOwner {
        await writer.release()
        let next = try await custody.writer()
        let estimate = ServerClockEstimate(time: time.timeSource)
        let refresher = try await TokenRefresher.start(
            writer: next, account: custody.account, registry: registry, sender: sender, estimate: estimate, time: time.timeSource)
        return NextOwner(writer: next, refresher: refresher, estimate: estimate)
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
