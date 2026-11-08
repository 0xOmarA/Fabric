import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation

/// One launch of the production `ProcessRuntime` whose requests go to a `MemoryHomeserver`, for the capability tests of
/// key backup's account data and bootstrap item (EI 1.12, 1.27; the A49 and A50 repairs): `m.key_backup` arrives in a
/// `/sync` answer the runtime's own sync engine applies, the version read is the one the owner's first transaction asked
/// for, uploads are the runtime's own backup job's, and identity operations run in its intent engine. The server answers
/// nothing on its own: every request parks until the test answers it.
struct BackupLaunch: Sendable {
    /// The account's encrypted rooms.
    static let rooms = [try! RoomId("!backup1:fabric.test"), try! RoomId("!backup2:fabric.test")]
    /// The other member of the rooms.
    static let carol = try! UserId("@carol:fabric.test")
    /// Carol's only device.
    static let carolPhone = try! DeviceId("CAROLPHONE")
    /// `GET /room_keys/version`.
    static let versionRead = RequestPattern(.get, "/_matrix/client/v3/room_keys/version")
    /// Every backup-version write (`POST`, `PUT`, `DELETE` of `/room_keys/version...`).
    static let versionWrites = [
        RequestPattern(.post, pathPrefix: "/_matrix/client/v3/room_keys/version"),
        RequestPattern(.put, pathPrefix: "/_matrix/client/v3/room_keys/version"),
        RequestPattern(.delete, pathPrefix: "/_matrix/client/v3/room_keys/version"),
    ]
    /// `PUT /room_keys/keys?version=...`, an upload chunk.
    static let upload = RequestPattern(.put, "/_matrix/client/v3/room_keys/keys")

    /// The homeserver.
    let server: MemoryHomeserver
    /// The process runtime and the account's runtime.
    let launch: PolicyLaunch
    /// The app process's environment the runtime runs over; a relaunch runs a new runtime over the same one.
    let unit: RuntimeUnit
    /// The signed-in account.
    let account: RegisteredAccount

    /// A restore's fetch of one room's keys (`GET /room_keys/keys/{roomId}`), answered with no sessions so the restore the
    /// held key starts finishes at once.
    static let roomRestore = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/room_keys/keys/")

    /// Starts a process runtime that owns a signed-in account of `access`; the server's wall clock reads the instant the
    /// launch tells the account's homeserver clock, so the `Date` of an answer never moves that clock.
    static func start(access: AccountAccess = .member) async throws -> BackupLaunch {
        try await signedIn(access: access).launch()
    }

    /// A signed-in account of `access` over a new server and environment, whose runtime has not started yet: a crash test
    /// starts it inside the crash scope over `root` it arms.
    static func signedIn(access: AccountAccess = .member) async throws -> BackupAccount {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time, epoch: PolicyLaunch.now)
        server.answerAlways(Self.roomRestore, with: .response(.ok(["sessions": .object(JSONObject())])))
        let unit = try await RuntimeUnit.make(sender: server.sender(time: time.timeSource))
        return BackupAccount(server: server, unit: unit, account: try await unit.signIn(access: access))
    }

    /// Quits this launch's runtime, as a restart of the app does, and starts a new one over the same environment, store
    /// and server: whatever the first left in its journals the second resumes.
    func relaunch() async throws -> BackupLaunch {
        await launch.quit()
        return try await BackupAccount(server: server, unit: unit, account: account).launch()
    }

    /// The account's own device.
    var own: OwnDevice {
        get async { await launch.owner.context.own }
    }

    /// Answers the next `GET /room_keys/version` with version `name`, whose `auth_data` names `key`'s public half, once it
    /// arrives (the `count`-th read of the launch).
    func answerVersionRead(_ count: Int, with name: String, openedBy key: BackupPrivateKey) async {
        _ = await server.awaitRequest(Self.versionRead, count: count)
        _ = server.answer(
            Self.versionRead,
            with: .ok([
                "algorithm": "m.megolm_backup.v1.curve25519-aes-sha2", "auth_data": KeyBackupUnit.authData(of: key), "count": .number(JSONNumber(0)), "etag": "1",
                "version": .string(name),
            ]))
    }

    /// Answers the launch's first `/sync`, once it arrives, with a batch whose global account data holds one `m.key_backup`
    /// with `content`.
    func syncKeyBackup(_ content: String, batch: String) async throws {
        _ = await server.awaitRequest(RequestPattern.sync, count: 1)
        let text = #"{"next_batch":"\#(batch)","account_data":{"events":[{"type":"m.key_backup","content":\#(content)}]},"rooms":{"join":{}}}"#
        _ = server.answer(RequestPattern.sync, with: .ok(try JSONDocument.parse(Array(text.utf8)).root.decode(JSONValue.self)))
    }

    /// Stores `key` as the account's backup key, as secret sharing from a verified own device does.
    func hold(_ key: BackupPrivateKey) async throws {
        let material = try PrivateKeyMaterial(key.key.secret)
        let publicKey = key.publicKey.bytes
        try await launch.write { txn throws(StoreFailure) in
            try PrivateKeyStore.store(material, as: .backupDecryption, publicKey: publicKey, source: .secretShare, in: &txn)
        }
    }

    /// Joins the rooms with carol, whose device the account has an Olm session with, so a room key can be created.
    func seedRooms() async throws {
        try await launch.seed(rooms: Self.rooms, peer: Self.carol, device: Self.carolPhone)
    }

    /// Creates the outbound session of `room`, whose inbound copy is a session waiting for upload. The account's and carol's
    /// device lists are first recorded as queried at the server's time now (the server's clock starts at the instant the
    /// launch's homeserver clock observed and never moves), so the share needs no key query.
    func createRoomKey(in room: RoomId) async throws {
        let now = server.now
        let me = await launch.owner.context.user
        try await launch.write { txn throws(StoreFailure) in
            for user in [me, Self.carol] {
                let nid = try txn.intern(user)
                guard case .found(let record) = try TrackedUserStore.user(nid, in: txn) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the user is not tracked"))
                }
                _ = try TrackedUserStore.recordQueried(PendingQuery(nid: nid, user: user, generation: record.generation), validation: .at(now), in: &txn)
            }
        }
        _ = try await launch.prepare(room)
    }

    /// The backup state, the `backupDecided` row and whether `m.key_backup` is stored, once `reached` holds for them,
    /// re-read on every commit of the account's feed, so the wait ends with the commit that made them and never on a clock.
    func follow(until reached: @Sendable (BackupReading) -> Bool) async throws -> BackupReading {
        let subscription = launch.owner.feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while true {
            let reading = try await reading()
            if reached(reading) {
                return reading
            }
            guard await wakeups.next() != nil else {
                return reading
            }
            _ = subscription.drain()
        }
    }

    /// The backup state, the `backupDecided` row, whether `m.key_backup` is stored and the live version reads, now.
    func reading() async throws -> BackupReading {
        try await launch.owner.readers.read { snapshot throws(StoreFailure) in
            let row = try DeviceBootstrap.rows(in: snapshot).first { $0.item == .backupDecided }
            return BackupReading(
                state: try BackupStateStore.current(in: snapshot), decided: row?.state, decidedWork: row?.work ?? .none,
                keyBackupStored: try snapshot.query(LaunchAccountData.count, "m.key_backup").first ?? 0 > 0,
                versionReads: try snapshot.query(LaunchIntentCount.ofKind, ReadBackupVersionKind.id.rawValue).first ?? 0)
        }.value
    }

    /// Whether the production upload job, over a snapshot now, has nothing to upload.
    func uploadJobDrained() async throws -> Bool {
        let own = await own
        let job = BackupUploadJob(device: own, sender: UnreachableServer(), creator: IntentCreator(kinds: await launch.owner.owner.assembly.kinds))
        return try await launch.owner.readers.read { snapshot throws(StoreFailure) -> Bool in
            guard case .drained = try job.prepareChunk(snapshot) else {
                return false
            }
            return true
        }.value
    }

    /// The decryption sources' backup status of a session of `room`, and the configuration's `m.key_backup` reading.
    func backupAnswers(in room: RoomId) async throws -> BackupAnswers {
        let own = await own
        let session = try FabricCore.MegolmSessionId("someSessionOfTheRoom")
        return try await launch.write { txn throws(StoreFailure) in
            BackupAnswers(
                session: try KeyBackupStatus().status(of: session, in: room, txn: txn),
                configuration: try AccountCryptoConfiguration.read(for: own, secretStorage: .loaded, in: txn).preference)
        }
    }

    /// The number of backup-version writes the server received.
    func versionWriteCount() -> Int {
        Self.versionWrites.map { server.count(matching: $0) }.reduce(0, +)
    }

    /// Records `crossSigningReady` as declined, as the user's deferral does, so no silent cross-signing bootstrap takes the
    /// account-security lane the backup operations run on.
    func declineCrossSigning() async throws {
        try await launch.write { txn throws(StoreFailure) in try DeviceBootstrap.record(.crossSigningReady, as: .declined, in: &txn) }
    }

    /// Starts `prepared` in the owner, as the security pane's gateway does; its intent.
    func startOperation(_ prepared: PreparedIdentityOperation) async throws -> IntentID {
        let operations = IdentityOperations(kinds: await launch.owner.owner.assembly.kinds)
        return try await launch.write { txn throws(StoreFailure) in try operations.start(prepared, in: &txn) }
    }

    /// The journal status of `operation` once it ended, re-read on every commit.
    func ended(_ operation: IntentID) async throws -> IdentityOperationStatus {
        let subscription = launch.owner.feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while true {
            let status = try await launch.owner.readers.read { snapshot throws(StoreFailure) in try IdentityOperations.status(of: operation, in: snapshot) }
                .value
            if case .ended = status {
                return status
            }
            guard await wakeups.next() != nil else {
                return status
            }
            _ = subscription.drain()
        }
    }

    /// The account-data document `type`'s path for the account.
    func accountDataPath(_ type: String) async -> String {
        let me = await launch.owner.context.user
        return ServerRequest(GetAccountData(userId: me, type: type), scope: .anonymous(try! HomeserverURL(validating: "https://memory.invalid"))).path
    }

    /// Quits the runtime, then stops the server, so no request stays parked.
    func quit() async {
        await launch.quit()
        server.shutDown()
    }
}

/// A signed-in account, its server and its app process's environment, before or between launches of its runtime.
struct BackupAccount: Sendable {
    /// The homeserver.
    let server: MemoryHomeserver
    /// The app process's environment.
    let unit: RuntimeUnit
    /// The signed-in account.
    let account: RegisteredAccount

    /// The data root every store of the account lies under: the world a crash scope arms.
    var root: URL {
        unit.paths.root
    }

    /// The account-data document `type`'s path for the account.
    func accountDataPath(_ type: String) -> String {
        ServerRequest(GetAccountData(userId: account.userId, type: type), scope: .anonymous(try! HomeserverURL(validating: "https://memory.invalid"))).path
    }

    /// Starts a process runtime that owns the account.
    func launch() async throws -> BackupLaunch {
        BackupLaunch(server: server, launch: try await PolicyLaunch.start(unit, account: account), unit: unit, account: account)
    }
}

/// What the store says about key backup at one commit.
struct BackupReading: Sendable, Equatable {
    /// `backup_state`.
    let state: BackupState
    /// The `backupDecided` row's state.
    let decided: BootstrapState?
    /// The work the row records.
    let decidedWork: BootstrapWork
    /// Whether the `m.key_backup` document is stored.
    let keyBackupStored: Bool
    /// The live `e2ee.readBackupVersion` intents.
    let versionReads: Int64
}

/// The backup's answers that must agree.
struct BackupAnswers: Sendable, Equatable {
    /// The decryption sources' answer for a session.
    let session: BackupForSession
    /// The configuration verdict's reading of `m.key_backup`.
    let configuration: BackupPreferenceRead
}

/// Whether a global account-data document of a type is stored.
private enum LaunchAccountData: StoreQuery {
    /// The count.
    case count

    /// The type.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?" }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The live intents of one kind.
private enum LaunchIntentCount: StoreQuery {
    /// By kind.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL; states 1 to 3 are pending, awaiting observation and parked.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = ? AND state IN (1, 2, 3)" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
