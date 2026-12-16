import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricStore
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization

/// A bound account store with legacy (or OAuth) credentials, its sealing-key item in a `KeychainDouble`, an `active` registry
/// row, and recording doubles for everything FabricRuntime wires into the logout journal: the wipe lease, the
/// notification removal and the request coordinator.
struct JournalFixture {
    /// The store, keychain and host of the account.
    let custody: CustodyFixture
    /// The registry, opened as the app.
    let registry: AccountRegistry
    /// The registry's pending-logout rows.
    let logouts: PendingServerLogouts
    /// The coordinator double.
    let sender: ScriptedSender
    /// What the lease provider and the notification removal saw, in order.
    let events: JournalEvents
    /// The lease provider double.
    let leases: RecordingLeases
    /// The signals the journal posted.
    let signals: RecordedSignals
    /// The clocks of the server logout's backoff.
    let time: ManualTimeSource

    /// The token the store's credentials hold.
    static let token = "token-of-the-device-to-sign-out"

    /// The OAuth session of `make(credentials: .oauth)`: client `client-1` and a declared revocation endpoint.
    static let oauthSession = OAuthSession(
        issuer: "https://auth.example.org/", clientId: "client-1", tokenEndpoint: try! EndpointURL("https://auth.example.org/oauth2/token"),
        revocationEndpoint: try! EndpointURL("https://auth.example.org/oauth2/revoke"))

    /// The refresh token of `make(credentials: .oauth)`.
    static let oauthRefresh = "refresh-of-the-device-to-sign-out"

    /// The refresh token of `make(credentials: .legacyRefreshable)`.
    static let legacyRefresh = "legacy-refresh-of-the-device-to-sign-out"

    /// A fixture whose store holds `credentials` (legacy by default) and whose server answers every logout with 2xx.
    static func make(credentials: JournalCredentials = .legacy) async throws -> JournalFixture {
        let open = try await writing(credentials: credentials)
        await open.writer.release()
        return open.fixture
    }

    /// `make`'s fixture with the store's setup writer still holding the store, as an owner that has not yet yielded
    /// holds it (`CustodyFixture.writing`); the test releases it.
    static func writing(credentials: JournalCredentials = .legacy) async throws -> WritingJournalFixture {
        let open: WritingCustodyFixture
        switch credentials {
        case .legacy:
            open = try await CustodyFixture.writing(credentials: StoredToken(token: token, generation: 0))
        case .legacyRefreshable:
            open = try await CustodyFixture.writing()
            let tokens = IssuedTokens(
                access: AccessToken(token), refresh: .issued(RefreshToken(legacyRefresh)), lifetime: .unstated,
                issuedAt: .unknown(.notReportedByServer))
            _ = try await open.writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context) { txn throws(StoreFailure) in
                try CredentialsRecord.create(NewCredentials(api: .legacy, tokens: tokens), in: &txn)
            }
        case .oauthWithoutRevocation:
            open = try await CustodyFixture.writing()
            let session = OAuthSession(
                issuer: oauthSession.issuer, clientId: oauthSession.clientId, tokenEndpoint: oauthSession.tokenEndpoint, revocationEndpoint: nil)
            let tokens = IssuedTokens(
                access: AccessToken(token), refresh: .issued(RefreshToken(oauthRefresh)), lifetime: .unstated,
                issuedAt: .unknown(.notReportedByServer))
            _ = try await open.writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context) { txn throws(StoreFailure) in
                try CredentialsRecord.create(NewCredentials(api: .oauth(session), tokens: tokens), in: &txn)
            }
        case .oauth:
            open = try await CustodyFixture.writing()
            let tokens = IssuedTokens(
                access: AccessToken(token), refresh: .issued(RefreshToken(oauthRefresh)), lifetime: .unstated,
                issuedAt: .unknown(.notReportedByServer))
            _ = try await open.writer.write(.commandImport(TraceID.random()), context: CustodyFixture.context) { txn throws(StoreFailure) in
                try CredentialsRecord.create(NewCredentials(api: .oauth(oauthSession), tokens: tokens), in: &txn)
            }
        }
        let custody = open.fixture
        let signals = RecordedSignals()
        let registry = try await custody.activeRegistry(as: .app, signals: signals)
        let events = JournalEvents()
        let sender = ScriptedSender()
        sender.script(.logout, .value(JSONObject()), times: 10)
        let fixture = JournalFixture(
            custody: custody, registry: registry, logouts: try await PendingServerLogouts.open(custody.paths, profile: .host),
            sender: sender, events: events, leases: RecordingLeases(events: events), signals: signals, time: ManualTimeSource())
        return WritingJournalFixture(fixture: fixture, writer: open.writer)
    }

    /// The account.
    var account: AccountKey { custody.account }

    /// The keychain.
    var keychain: KeychainDouble { custody.keychain }

    /// The pending-logout item's name.
    var pendingItem: KeychainItemName {
        KeychainNamespace.testRun("unit").pendingLogoutItem(account)
    }

    /// The account directory.
    var directory: URL { custody.store.paths.directory }

    /// The user's confirmation of the logout.
    var consent: DestructiveConsent {
        DestructiveConsent(confirming: .account(account))
    }

    /// A journal of this fixture's parts, as a process of `writer`'s role builds it, whose notification removal ends
    /// as `wipeEnd` says, and whose servers' reachability `reachability` reports.
    func journal(
        registry other: AccountRegistry? = nil, logouts otherLogouts: PendingServerLogouts? = nil, sender otherSender: ScriptedSender? = nil,
        signals otherSignals: (any ProcessSignals)? = nil, wipeEnd: NotificationWipeEnd = .completed,
        reachability: any ServerReachabilitySource = UnfollowedReachability()
    ) -> RegistryJournalRunner {
        let planner = StoreServerLogoutPlanner(custody: custody.custody, custodian: custody.custodian, paths: custody.paths, profile: .host)
        return RegistryJournalRunner(
            parts: JournalParts(
                registry: other ?? registry, logouts: otherLogouts ?? logouts, custodian: custody.custodian, planner: planner,
                leases: leases, notifications: RecordingNotifications(events: events, leases: leases, directory: directory, end: wipeEnd),
                sender: otherSender ?? sender, signals: otherSignals ?? signals, paths: custody.paths, time: time.timeSource, jitter: .none,
                reachability: reachability))
    }

    /// The account's registry stage.
    func stage() async throws -> AccountStage {
        try await custody.registryRow(registry).stage
    }
}

/// Which API issued the credentials a journal fixture's store holds.
enum JournalCredentials: Sendable {
    /// Legacy: an access token only.
    case legacy
    /// Legacy with a refresh token, as every password and single sign-on sign-in asks for: `JournalFixture.token` and
    /// `JournalFixture.legacyRefresh`.
    case legacyRefreshable
    /// OAuth 2.0 from a server whose metadata named no revocation endpoint (a non-conforming server): the logout is
    /// `POST /logout`, and nothing on this Mac can renew its token.
    case oauthWithoutRevocation
    /// OAuth 2.0: `JournalFixture.oauthSession` with an access and a refresh token.
    case oauth
}

/// A journal fixture whose store's setup writer still holds the store (`JournalFixture.writing`).
struct WritingJournalFixture {
    /// The fixture.
    let fixture: JournalFixture
    /// The writer holding the store; the test releases it.
    let writer: FencedWriter
}

/// What the journal's collaborators saw, in order.
final class JournalEvents: Sendable {
    /// The events.
    private let log = Mutex<[JournalEvent]>([])

    /// No events yet.
    init() {}

    /// Appends `event`.
    func record(_ event: JournalEvent) {
        log.withLock { $0.append(event) }
    }

    /// The events so far.
    var recorded: [JournalEvent] {
        log.withLock { $0 }
    }
}

/// One thing a collaborator of the journal saw.
enum JournalEvent: Sendable, Equatable {
    /// The provider handed out the lease.
    case leaseAcquired
    /// The provider refused the lease.
    case leaseRefused
    /// The lease was released.
    case leaseReleased
    /// Notifications were removed, with whether the lease was held and whether the directory was still there.
    case notificationsRemoved(LeaseHolding, DirectoryState)
}

/// Whether the lease was held at an event.
enum LeaseHolding: Sendable, Equatable {
    /// Held.
    case held
    /// Not held.
    case free
}

/// Whether the account directory existed at an event.
enum DirectoryState: Sendable, Equatable {
    /// At its path.
    case present
    /// Gone.
    case gone
}

/// A lease provider standing for PN's `OwnershipCoordinator.acquireForWipe`: it hands out leases (or refuses
/// with a chosen failure) and records both.
final class RecordingLeases: WipeLeaseProvider {
    /// The event log.
    private let events: JournalEvents
    /// The refusal, if armed, and whether a lease is out.
    private let state = Mutex(LeaseState())

    /// A provider recording into `events`.
    init(events: JournalEvents) {
        self.events = events
    }

    /// Every later acquisition fails with `failure` until `grant()`.
    func refuse(with failure: WipeLeaseFailure) {
        state.withLock { $0.refusal = failure }
    }

    /// Every later acquisition finds the account already wiped until `grant()`: `retire` runs first, as another
    /// process's journal moving the directory to its tombstone after this journal found it present, then the
    /// acquisition fails `alreadyWiped`, as PN's coordinator does when the directory is gone.
    func findWiped(after retire: @escaping @Sendable () throws -> Void) {
        state.withLock { $0.retire = retire }
    }

    /// Acquisitions succeed again.
    func grant() {
        state.withLock { state in
            state.refusal = nil
            state.retire = nil
        }
    }

    /// Whether a lease is out now.
    var holding: LeaseHolding {
        state.withLock { $0.out ? .held : .free }
    }

    /// Hands out a lease or refuses.
    func acquireForWipe(_ account: AccountKey) async throws(WipeLeaseFailure) -> any WipeLease {
        if let retire = state.withLock({ $0.retire }) {
            do {
                try retire()
            } catch {
                throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "the test's retirement failed: \(error)")))
            }
            events.record(.leaseRefused)
            throw .alreadyWiped
        }
        if let refusal = state.withLock({ $0.refusal }) {
            events.record(.leaseRefused)
            throw refusal
        }
        state.withLock { $0.out = true }
        events.record(.leaseAcquired)
        return RecordedLease(account: account, release: { [self] in
            state.withLock { $0.out = false }
            events.record(.leaseReleased)
        })
    }
}

/// The state of a `RecordingLeases`.
private struct LeaseState {
    /// The armed refusal.
    var refusal: WipeLeaseFailure?
    /// The armed retirement that comes before an `alreadyWiped`.
    var retire: (@Sendable () throws -> Void)?
    /// Whether a lease is out.
    var out = false
}

/// A lease that records its release.
struct RecordedLease: WipeLease {
    /// The account.
    let account: AccountKey
    /// What releasing does.
    let release: @Sendable () -> Void

    /// Releases.
    func release() async {
        release()
    }
}

/// The notification removal standing for FabricRuntime's adapter over `NotificationWipe.removeDelivered`.
struct RecordingNotifications: NotificationWiping {
    /// The event log.
    let events: JournalEvents
    /// The lease provider, to tell whether a lease is out.
    let leases: RecordingLeases
    /// The account directory.
    let directory: URL
    /// How every removal ends.
    let end: NotificationWipeEnd

    /// Records the removal with the lease and directory state at that moment.
    func removeDelivered(account: AccountKey) async -> NotificationWipeEnd {
        let present = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
        events.record(.notificationsRemoved(leases.holding, present ? .present : .gone))
        return end
    }
}

/// The signals of another process delivered to the journal, and the journal's own posts observable as they
/// happen.
final class RelaySignals: ProcessSignals {
    /// The other process's signals.
    private let delivered: TrackedStream<FabricStore.ProcessSignal>
    /// Feeds `delivered`.
    private let deliver: TrackedStream<FabricStore.ProcessSignal>.Continuation
    /// This process's posts.
    let posts: AsyncStream<FabricStore.ProcessSignal>
    /// Feeds `posts`.
    private let post: AsyncStream<FabricStore.ProcessSignal>.Continuation

    /// No signals yet.
    init() {
        let deliveries = TrackedStream<FabricStore.ProcessSignal>.makeStream()
        delivered = deliveries.stream
        deliver = deliveries.continuation
        (posts, post) = AsyncStream.makeStream(of: FabricStore.ProcessSignal.self)
    }

    /// Delivers `signal` as another process posting it.
    func announce(_ signal: FabricStore.ProcessSignal) {
        deliver.yield(signal)
    }

    /// Records this process's post.
    func post(_ signal: FabricStore.ProcessSignal) {
        post.yield(signal)
    }

    /// The other process's signals (one subscriber).
    func incoming() -> TrackedStream<FabricStore.ProcessSignal> {
        delivered
    }
}

/// `owner.lock` held by the test itself, as the process's own ownership would hold it: a lock the journal must
/// never try to take, since a second open in the same process conflicts with the holder (backbone F1).
final class HeldLockFile: Sendable {
    /// The open, locked file.
    private let handle: FileHandle

    /// Creates `url` with `record` as its contents and locks it exclusively.
    init(_ url: URL, record: String) throws {
        FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data(record.utf8))
        handle = try FileHandle(forUpdating: url)
        guard flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw FixtureError.storeSetup
        }
    }

    /// The file's contents now, read through the held descriptor.
    func contents() throws -> String {
        try handle.seek(toOffset: 0)
        return String(decoding: try handle.readToEnd() ?? Data(), as: UTF8.self)
    }

    /// Unlocks and closes.
    deinit {
        flock(handle.fileDescriptor, LOCK_UN)
        try? handle.close()
    }
}
