import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization

/// A temporary account store with FabricStore's `datacore` and FabricAccount's `account` modules, its binding
/// row written as login leaves it, and a matching sealing-key item in a `KeychainDouble`: the starting point of
/// every custody test. It is a `KeychainFixture` with the store on top; the store is cloned from the process's
/// template (`StoreTemplates`) under the item's store ID, so no test pays for creating one.
///
/// The custodian measures its Keychain deadlines on `keychainClock`, which nothing advances but a test about a
/// deadline: a custody check always ends with the double's answer, never with a deadline that a busy machine let pass.
struct CustodyFixture {
    /// The Keychain part: the account, the item, the double and the custodian.
    let secrets: KeychainFixture
    /// The data root.
    let paths: FabricPaths
    /// The store.
    let store: StoreLocation
    /// The modules of the store.
    let modules: SchemaModuleSet
    /// This Mac.
    let host: HostIdentityDouble

    /// A bound store at watermark 0 and its item at watermark 0, on the host the double names, with Keychain
    /// deadlines measured on `keychainClock`, and a `credentials` row holding `credentials` if given.
    static func make(keychainClock: ManualTimeSource = ManualTimeSource(), credentials: StoredToken? = nil) async throws
        -> CustodyFixture
    {
        let open = try await writing(keychainClock: keychainClock, credentials: credentials)
        await open.writer.release()
        return open.fixture
    }

    /// `make`'s store with its setup writer still holding it, for a test that writes again: acquiring the store a
    /// second time costs a dedicated thread and a generation bump that such a test has no use for. The writer seals
    /// with the item's key bytes directly (`FixedKey`), so its rows read back under the key a custody check publishes,
    /// and it writes before any check has run; a test of the writer's own custody acquires one with `writer()`.
    static func writing(keychainClock: ManualTimeSource = ManualTimeSource(), credentials: StoredToken? = nil)
        async throws -> WritingCustodyFixture
    {
        let secrets = try KeychainFixture.make(keychainClock: keychainClock)
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let store = StoreLocation(root: paths, account: secrets.account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, AccountModule.self])
        try await StoreTemplates.createAccountStore(store, identity: secrets.storeID, modules: modules, creator: .app)
        let host = HostIdentityDouble()
        let fixture = CustodyFixture(secrets: secrets, paths: paths, store: store, modules: modules, host: host)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(
            store: store, lease: lease, registry: .empty, sealing: FixedKey(bytes: secrets.keyBytes), feed: ChangeFeed())
        let binding = NewIdentityBinding(
            storeID: secrets.storeID, userId: try UserId("@alice:example.org"), deviceId: try DeviceId("ALICEDEVICE"),
            hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: secrets.expectedKeyCheck),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
            if let credentials {
                try Self.upsert(credentials, in: &txn)
            }
        }
        return WritingCustodyFixture(fixture: fixture, writer: writer)
    }

    /// The account.
    var account: AccountKey { secrets.account }
    /// The store's ID.
    var storeID: StoreID { secrets.storeID }
    /// The sealing key's bytes.
    var keyBytes: [UInt8] { secrets.keyBytes }
    /// The Keychain.
    var keychain: KeychainDouble { secrets.keychain }
    /// The clocks of the custodian's Keychain deadlines.
    var keychainClock: ManualTimeSource { secrets.keychainClock }
    /// The custodian over the double.
    var custodian: KeyCustodian { secrets.custodian }
    /// The item's name.
    var item: KeychainItemName { secrets.item }

    /// A custody check over the double, this host and the store file.
    var custody: StoreCustody {
        StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths)
    }

    /// Another process on the same Mac: a custodian of its own over the same keychain, so its slots start
    /// empty and its calls run on lanes of its own, with its deadlines on the same Keychain clock.
    func anotherProcess() -> ProcessView {
        let custodian = secrets.anotherCustodian()
        return ProcessView(
            custodian: custodian,
            custody: StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths))
    }

    /// HMAC-SHA-256(key, "fabric.sealing.check" ‖ store ID), computed with CryptoKit.
    var expectedKeyCheck: [UInt8] {
        secrets.expectedKeyCheck
    }

    /// The store as the watermark mirror names it: its ID and the CryptoKit key check of the fixture's key.
    func mirroredStore() throws -> MirroredStore {
        try secrets.mirroredStore()
    }

    /// EI 1.6's item layout: version 1, store ID, key, big-endian watermark.
    func itemBytes(watermark: UInt64, storeID other: StoreID? = nil, key: [UInt8]? = nil) -> [UInt8] {
        secrets.itemBytes(watermark: watermark, storeID: other, key: key)
    }

    /// The watermark the item records now, read from its bytes.
    var keychainWatermark: UInt64? {
        secrets.keychainWatermark
    }

    /// Acquires the store as the app and builds its writer.
    func writer(feed: ChangeFeed = ChangeFeed()) async throws -> FencedWriter {
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        return try FencedWriter(
            store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: account), feed: feed)
    }

    /// A reader pool on the store with the account's published key.
    func readers() throws -> ReaderPool {
        try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: custodian.sealingKey(for: account))
    }

    /// Advances the store's custody watermark by one in its own fenced transaction, as an outbound crypto
    /// write does (EI 1.7), and returns the new value.
    @discardableResult
    static func advanceWatermark(_ writer: FencedWriter) async throws -> UInt64 {
        let committed = try await writer.write(.commandImport(TraceID.random()), context: context) {
            txn throws(StoreFailure) -> Int64? in
            try txn.execute(WatermarkAdvance.advance, NoBindings(), effect: .bookkeeping)
            return try txn.query(WatermarkRead.current, NoBindings()).first
        }
        guard let value = committed.value, let watermark = UInt64(exactly: value) else {
            throw FixtureError.storeSetup
        }
        return watermark
    }

    /// Writes the `credentials` row with `token` sealed under the account's published key at `generation`, as
    /// login or a refresh stores it.
    static func storeCredentials(_ writer: FencedWriter, token: String, generation: Int64) async throws {
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try upsert(StoredToken(token: token, generation: generation), in: &txn)
        }
    }

    /// Writes the `credentials` row of `credentials` in `txn`, its token sealed under the writer's key.
    private static func upsert(_ credentials: StoredToken, in txn: inout WriteTransaction) throws(StoreFailure) {
        let sealed = try txn.seal(
            Array(credentials.token.utf8), column: AccountSealedColumns.accessToken,
            rowKey: AccountSealedColumns.credentialsRowKey)
        try txn.execute(CredentialsWrite.upsert, Parameters(credentials.generation, sealed), effect: .bookkeeping)
    }

    /// The registry of this root, opened as `writer`, with the account registered and moved to `active` by the
    /// app (login completed).
    func activeRegistry(as writer: RegistryWriter, signals: RecordingSignals = RecordingSignals()) async throws
        -> AccountRegistry
    {
        let app = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        try await ActiveAccount.register(account, in: app)
        guard writer != .app else {
            return app
        }
        return try await AccountRegistry.open(paths, writer: writer, profile: .host, signals: signals)
    }

    /// The account's registry row.
    func registryRow(_ registry: AccountRegistry) async throws -> RegisteredAccount {
        guard case .found(let row) = try await registry.account(account) else {
            throw FixtureError.registrySetup
        }
        return row
    }

    /// The bytes of the store file and its WAL, hashed: unchanged bytes mean nothing was written.
    func storeDigest() throws -> String {
        let files = [store.paths.store, URL(filePath: store.paths.store.path(percentEncoded: false) + "-wal")]
        let data = try files.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
            .map { try Data(contentsOf: $0) }
        return SHA256.hash(data: data.reduce(Data(), +)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// A commit context for tests, stamped with an instant of a manual clock: no decision the fixtures commit reads
    /// the time.
    static var context: CommitContext {
        let now = commitClock.continuous.continuousInstant
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// The clock the fixtures' commit contexts are stamped from; it never moves.
    private static let commitClock = ManualTimeSource()
}

/// A custody fixture whose setup writer still holds its store (`CustodyFixture.writing`).
struct WritingCustodyFixture {
    /// The fixture.
    let fixture: CustodyFixture
    /// The writer that set the store up; the test releases it.
    let writer: FencedWriter
}

/// The `credentials` row a fixture writes: a legacy access token at a generation.
struct StoredToken {
    /// The access token.
    let token: String
    /// Its generation (a negative one is undecodable).
    let generation: Int64
}

/// The registry row of the fixtures' account as login leaves it.
enum ActiveAccount {
    /// Registers `account` (alice's `ALICEDEVICE` on example.org) through the app's `registry` and moves it through
    /// `creating(.creatingStore)` to `active`, unless the row exists already.
    static func register(_ account: AccountKey, in registry: AccountRegistry, access: AccountAccess = .member) async throws {
        guard case .confirmedAbsent = try await registry.account(account) else {
            return
        }
        let row = try await registry.create(
            NewRegistration(
                key: account, userId: try UserId("@alice:example.org"), deviceId: try DeviceId("ALICEDEVICE"),
                homeserver: try HomeserverURL(validating: "https://example.org"), access: access, replaces: .original, signIn: .notRecorded))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw FixtureError.registrySetup
        }
    }
}

/// One process's custody objects.
struct ProcessView {
    /// Its custodian.
    let custodian: KeyCustodian
    /// Its custody check.
    let custody: StoreCustody
}

/// A Mac whose UUID and boot session a test chooses (EI 4.4 `HostIdentityDouble`).
final class HostIdentityDouble: HostIdentitySource {
    /// The answers.
    private let state = Mutex(HostAnswers(host: Array(repeating: 0x11, count: 16), boot: Array(repeating: 0x22, count: 16)))

    /// The default Mac.
    init() {}

    /// Makes the double another Mac.
    func becomeAnotherMac() {
        state.withLock { $0.host = Array(repeating: 0x99, count: 16) }
    }

    /// This Mac's UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: state.withLock { $0.host })
    }

    /// The boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: state.withLock { $0.boot })
    }
}

/// The answers of a `HostIdentityDouble`.
private struct HostAnswers {
    /// The host UUID bytes.
    var host: [UInt8]
    /// The boot session bytes.
    var boot: [UInt8]
}

/// Advances the custody watermark once, as FabricE2EE's repositories do.
enum WatermarkAdvance: StoreStatement {
    /// `+1`, recording this transaction's commit.
    case advance

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE identity_binding
        SET watermark = watermark + 1, watermark_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        WHERE id = 1
        """
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Writes the one `credentials` row (legacy API, idle refresh, no schedule).
enum CredentialsWrite: StoreStatement {
    /// Insert or replace the row.
    case upsert

    /// Generation and sealed access token.
    typealias Bindings = Parameters<Int64, SealedBlob>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO credentials
          (id, generation, auth_api, access_token, refresh_token, oauth_session, refresh_state, refresh_due_at, expires_at)
        VALUES (1, ?, 1, ?, NULL, NULL, 1, NULL, NULL)
        """
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// A fixture step that could not be set up.
enum FixtureError: Error {
    /// The registry did not reach the stage the test starts from.
    case registrySetup
    /// The store did not hold the row the test reads.
    case storeSetup
}

/// Reads the custody watermark.
enum WatermarkRead: StoreQuery {
    /// The value.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The watermark.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT watermark FROM identity_binding WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// A process-signal sink that records what was posted.
final class RecordingSignals: ProcessSignals {
    /// The posted signals.
    private let posted = Mutex<[ProcessSignal]>([])

    /// No signals yet.
    init() {}

    /// What was posted, in order.
    var signals: [ProcessSignal] {
        posted.withLock { $0 }
    }

    /// Records `signal`.
    func post(_ signal: ProcessSignal) {
        posted.withLock { $0.append(signal) }
    }

    /// No incoming signals.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}

/// CryptoKit computations of EI's documented formulas, independent of FabricAccount's code.
enum CryptoOracle {
    /// HMAC-SHA-256(key, "fabric.sealing.check" ‖ store ID).
    static func keyCheck(key: [UInt8], storeID: StoreID) -> [UInt8] {
        let mac = HMAC<SHA256>.authenticationCode(
            for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: key))
        return Array(mac)
    }
}

