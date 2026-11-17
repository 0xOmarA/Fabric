import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestServer
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// One device of alice with production's identity operations over a template-cloned account store, on production's
/// intent engine and a manual clock nobody moves, sending to an `IdentityKeyServer`: the key upload, own device-list
/// query and backup version read kinds, `e2ee.identityOperation` over DC's shared-document editor, and FabricRuntime's
/// backup-version recorder. No backup job runs by itself: a restore's rows stay as the operations and the test leave
/// them, and production's upload job runs only when a test drains it (`drainUploads()`).
/// Every request is answered by the server's routes on arrival, so `runUntilQuiescent()` brings each incarnation to its
/// end without moving a clock; a run that would need one fails on its round limit instead.
struct IdentityResetUnit {
    /// The store and its writer.
    let bound: BoundStore
    /// The writer's change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// This device.
    let own: OwnDevice
    /// The engine's clocks and tracked activity.
    let time: ManualTimeSource
    /// The server.
    let server: IdentityKeyServer
    /// The unit's sender to the server.
    let sender: any RequestSender

    /// The most incarnations, prompts and resumptions one operation may take.
    private static let roundLimit = 8

    /// A fresh device of `@alice:fabric.test` with its keys uploaded and its own device list fetched.
    static func make() async throws -> IdentityResetUnit {
        let feed = ChangeFeed()
        let bound = try await CryptoStore.bound(feed: feed)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: bound.fixture.store.account)
        let time = ManualTimeSource()
        let server = IdentityKeyServer(user: own.user)
        let sender = server.home.sender(time: time.timeSource)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: OpenCustody()))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ReadBackupVersionKind(device: own, sender: sender))
        let context = IdentityOperationContext(
            device: own, sender: sender,
            editing: SharedDocumentSecretEditor(editor: SharedDocumentEditor(account: own.user, accountKey: own.account, sender: sender), device: own.device),
            backupJobs: BackupJobs(), progress: BackupRowWaiter(readers: try bound.fixture.readers(), feed: feed, time: time.timeSource),
            creator: IntentCreator(kinds: kinds))
        try kinds.register(IdentityOperationsKind(context: context))
        let unit = IdentityResetUnit(bound: bound, feed: feed, kinds: kinds, own: own, time: time, server: server, sender: sender)
        try await unit.createDevice()
        return unit
    }

    /// Creates the Olm account with its first key upload asked for, as login does, then asks for the own device list,
    /// as `device_lists.changed` would, and runs both.
    private func createDevice() async throws {
        let own = own
        let creator = IntentCreator(kinds: kinds)
        try await write { txn throws(StoreFailure) in _ = try KeyMaintenance(creator: creator).createAccount(for: own, in: &txn) }
        try await settle()
        try await write { txn throws(StoreFailure) in
            let tracker = DeviceTracker(creator: creator)
            if try tracker.track([own.user], in: &txn) == 0 {
                try tracker.markDirty([own.user], in: &txn)
            }
        }
        try await settle()
    }

    /// Fabric bootstraps cross-signing and sets up recovery with a random key; returns the recovery key.
    func establishIdentity() async throws -> RecoveryKeyText {
        try await expectSuccess(of: try PreparedIdentityOperation.bootstrapCrossSigning(), "bootstrap")
        let setup = try PreparedIdentityOperation.setupRecovery(.random)
        guard let recoveryKey = setup.recoveryKey else {
            throw IdentityResetUnitError.noRecoveryKey
        }
        try await expectSuccess(of: setup, "setupRecovery")
        return recoveryKey
    }

    /// Fabric enables key backup unlocked by `recoveryKey`: a version signed by the master key and this device, its key
    /// in secret storage under the default key. The account data is mirrored into the store first, as sync would.
    func enableBackup(_ recoveryKey: RecoveryKeyText) async throws {
        let unlocked = try await unlock(recoveryKey)
        try await expectSuccess(of: try PreparedIdentityOperation.enableBackup(defaultKey: unlocked), "enableBackup")
    }

    /// Fabric resets the key backup with `consent`, the new key written under the default key `recoveryKey` unlocks,
    /// and runs it with a new engine per round until it settles; throws `stuck` when a round ends quiescent with the
    /// reset neither settled nor parked. The account data is mirrored into the store first, as sync would.
    func resetBackup(_ consent: BackupResetConsent, _ recoveryKey: RecoveryKeyText) async throws -> SettledOperation {
        let unlocked = try await unlock(recoveryKey)
        let id = try await start(try PreparedIdentityOperation.resetBackup(consent, defaultKey: unlocked))
        let outcome = try await drive(id)
        return SettledOperation(outcome: outcome, status: try await status(id))
    }

    /// Starts a reset of the key backup with `consent`, the new key written under the default key `recoveryKey` unlocks,
    /// without running it. The account data is mirrored into the store first, as sync would.
    func startResetBackup(_ consent: BackupResetConsent, _ recoveryKey: RecoveryKeyText) async throws -> IntentID {
        let unlocked = try await unlock(recoveryKey)
        return try await start(try PreparedIdentityOperation.resetBackup(consent, defaultKey: unlocked))
    }

    /// The store learns of `room`, as sync would record a joined room: a restore started from now on has a row for it.
    func learnRoom(_ room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in _ = try txn.intern(room) }
    }

    /// Asks for a read of the server's current backup version, as every relaunch does; an engine runs it.
    func requestBackupVersionRead() async throws {
        let creator = IntentCreator(kinds: kinds)
        try await write { txn throws(StoreFailure) in try BackupVersionReads(creator: creator).request(in: &txn) }
    }

    /// Fabric turns key backup off (`disableBackup`, Turn Off Key Backup): `m.key_backup` is `{enabled: false}` and the
    /// store's preference `disabled`.
    func disableBackup() async throws {
        try await expectSuccess(of: PreparedIdentityOperation.disableBackup(), "disableBackup")
    }

    /// Sync applies an `m.key_backup` another device of alice wrote, `enabled` as given, as the account-data step does: the
    /// preference is recorded and a version read asked for, which an engine runs.
    func applyKeyBackupPreference(enabled: Bool) async throws {
        let preferences = BackupPreferences(creator: IntentCreator(kinds: kinds))
        try await write { txn throws(StoreFailure) in try preferences.apply(KeyBackupContent(enabled: enabled), in: &txn) }
    }

    /// The store holds `count` Megolm sessions of one room (`BackupUnitStore.plant`), never uploaded: each waits for
    /// upload to whichever version the store knows as current.
    func plantSessions(_ count: Int64) async throws {
        try await write { txn throws(StoreFailure) in try BackupUnitStore.plant(sessions: count, uploadedTo: nil, in: &txn) }
    }

    /// The store holds `count` Megolm sessions of one room that bob shared, real ones the upload job can encrypt, never
    /// uploaded: each waits for upload to whichever version the store knows as current.
    func storeSessions(_ count: Int) async throws {
        let states = try (0..<count).map { _ in Megolm.inbound(fromOutbound: try Megolm.newOutbound()) }
        let curve = try Curve25519PrivateKey.generate().publicKey
        let claimed = try Ed25519PrivateKey.generate().publicKey
        let room = try BackupUnitStore.room()
        let bob = try UserId("@bob:fabric.test")
        try await write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: curve, user: try txn.intern(bob), claimedEd25519: claimed)
            let nid = try txn.intern(room)
            for state in states {
                _ = try InboundMegolmStore.insert(
                    NewInboundSession(
                        state: state, room: nid, sender: sender,
                        provenance: StoredProvenance(kind: .imported, payload: ProvenancePayload(bytes: [1])), sharedHistory: .shared),
                    in: &txn)
            }
        }
    }

    /// Runs production's upload job (`e2ee.backupUpload`, app role) through one drain until it is drained or waits out a
    /// backoff after a failed chunk; no clock moves, so a backoff ends the drain.
    @discardableResult
    func drainUploads() async throws -> DrainReport {
        var jobs = DeferredJobRegistry()
        try jobs.register(BackupUploadJob(device: own, sender: sender, creator: IntentCreator(kinds: kinds)))
        let drain = JobDrain(
            writer: bound.writer, readers: try bound.fixture.readers(), jobs: jobs, role: .app, time: time.timeSource, jitter: .none)
        return try await drain.drainAvailable()
    }

    /// Records the first `count` planted sessions as uploaded to the store's current version, as the upload job records a
    /// chunk the server took: none of them waits for upload any more.
    func recordPlantedSessionsUploaded(_ count: Int64) async throws {
        let sessions = try (1...count).map { try MegolmSessionId("planted-\($0)") }
        let planted = try RowVersion(1)
        try await write { txn throws(StoreFailure) in
            let generation = try BackupStateStore.current(in: txn).generation
            for session in sessions {
                try BackupEligibility.markUploaded(session, rowVersion: planted, generation: generation, in: &txn)
            }
        }
    }

    /// How many stored sessions wait for upload to the store's current version.
    func sessionsWaitingForUpload() async throws -> Int64 {
        try await read { snapshot throws(StoreFailure) in try BackupProgressRows.eligibleSessions(in: snapshot) }
    }

    /// The default key `recoveryKey` unlocks, read from secret storage's account data once it is mirrored into the store.
    private func unlock(_ recoveryKey: RecoveryKeyText) async throws -> UnlockedSecretStorageKey {
        try await mirrorAccountData()
        let contents = try await read { snapshot throws(StoreFailure) in try SecretStorageReading.contents(in: snapshot) }
        return try RecoveryValidator.unlock(.recoveryKey(recoveryKey), against: contents).get()
    }

    /// Runs `prepared` to its end and fails unless it succeeded.
    private func expectSuccess(of prepared: PreparedIdentityOperation, _ name: String) async throws {
        let id = try await start(prepared)
        let outcome = try await drive(id)
        guard case .succeeded = outcome else {
            throw IdentityResetUnitError.operationDidNotSucceed(name, String(describing: outcome))
        }
    }

    /// Starts `prepared` without running it.
    func start(_ prepared: PreparedIdentityOperation) async throws -> IntentID {
        let operations = IdentityOperations(kinds: kinds)
        return try await write { txn throws(StoreFailure) in try operations.start(prepared, in: &txn) }
    }

    /// Runs `prepared` in a crash scope over the store's root whose `halt` rule kills it at `point` (answering the
    /// password prompt inside the scope while the kill has not come), resumes it on the same store with new engines
    /// outside the scope until it settles, then runs one more engine, which must find nothing to do.
    func run(_ prepared: PreparedIdentityOperation, haltingAt point: ResetCrashPoint) async throws -> HaltedRun {
        let id = try await start(prepared)
        let halted = HaltRecord()
        let rule = CrashScopeRule(name: point.name, match: .index(point.step), action: .halt)
        let doomed = try await CrashPoints.withRules([rule], world: bound.fixture.rootURL, onHalt: { boundary in
            halted.record(boundary)
        }) { scope in
            try await incarnate(id, while: { scope.life == .alive })
        }
        let killed = halted.point
        let outcome = killed == nil ? doomed : try await drive(id)
        let before = server.received
        try await settle()
        let after = server.received
        let live = try await read { snapshot throws(StoreFailure) in try snapshot.query(LiveIntentCount.all, NoBindings()).first ?? 0 }
        return HaltedRun(
            haltedAt: killed, outcome: outcome, status: try await status(id), requestsAfterEnd: after - before, liveIntentsAfterEnd: live)
    }

    /// The pause an identity operation waits before it reads the own keys again after a read that did not show what it
    /// expects (`BackupRowWaiter.pause`, EI 1.28 steps 3, 5, 8 and 10): only time ends it, so a round moves the clock past it.
    static let publicationPause = "identity.publicationPause"
    /// The most such pauses one round passes (a check reads at most eight times).
    static let pauseLimit = 64

    /// Runs operation `id` with a new engine per incarnation, answering its password prompt, until it settles.
    private func drive(_ id: IntentID) async throws -> IntentOutcome {
        try await incarnate(id, while: { true })
    }

    /// Runs operation `id` until it settles or `alive` turns false: each round one new engine runs until quiescent, past
    /// the operation's read-again pauses; a prompt for the password is answered before the next round. Returns the last outcome seen (`engineStopped` when the
    /// world died first).
    private func incarnate(_ id: IntentID, while alive: () -> Bool) async throws -> IntentOutcome {
        for _ in 0..<Self.roundLimit {
            let engine = try engine()
            let watch = await engine.watch(id)
            _ = try await engine.runUntilQuiescent()
            var pauses = 0
            while watch.settled == nil, pauses < Self.pauseLimit, let first = time.sleepers.first, first.label == Self.publicationPause,
                let deadline = time.nextDeadline
            {
                await time.advance(by: deadline.after)
                _ = try await engine.runUntilQuiescent()
                pauses += 1
            }
            let settled = watch.settled
            await engine.stop()
            guard alive() else {
                return .engineStopped
            }
            switch settled {
            case .parked(.interactiveAuthRequired):
                try await answerPasswordPrompt(of: id)
            case .some(let outcome):
                return outcome
            case .none:
                throw IdentityResetUnitError.stuck(String(describing: try await status(id)))
            }
        }
        throw IdentityResetUnitError.stuck("after \(Self.roundLimit) rounds: \(String(describing: try await status(id)))")
    }

    /// Answers the password prompt operation `id` is parked at.
    private func answerPasswordPrompt(of id: IntentID) async throws {
        let challenge = try await read { snapshot throws(StoreFailure) -> UIAChallenge? in
            guard case .found(let payload) = try IntentRecords.payload(of: id, as: IdentityOperationsKind.self, in: snapshot) else {
                return nil
            }
            return payload.pendingChallenge
        }
        guard let challenge else {
            throw IdentityResetUnitError.notWaitingForAuthentication
        }
        let auth = UIAAuthData(
            session: challenge.session, stage: .password(identifier: .user(own.user.rawValue), password: Passphrase(IdentityKeyServer.password)))
        let operations = IdentityOperations(kinds: kinds)
        let reply = try await write { txn throws(StoreFailure) in try operations.provideAuthentication(auth, to: id, in: &txn) }
        guard case .resumed = reply else {
            throw IdentityResetUnitError.notWaitingForAuthentication
        }
    }

    /// Runs one engine until quiescent and stops it.
    private func settle() async throws {
        let engine = try engine()
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
    }

    /// Mirrors secret storage's account data from the server into the store, as sync would store it.
    private func mirrorAccountData() async throws {
        let documents = server.snapshot.accountData
        try await write { txn throws(StoreFailure) in
            try txn.execute(ResetAccountDataMirror.clearSecretStorage, .none, effect: .bookkeeping)
            for (type, content) in documents {
                try txn.execute(ResetAccountDataMirror.upsert, .typeAndContent(type, content.encoded()), effect: .bookkeeping)
            }
        }
    }

    /// Where operation `id` stands.
    func status(_ id: IntentID) async throws -> IdentityOperationStatus {
        try await read { snapshot throws(StoreFailure) in try IdentityOperations.status(of: id, in: snapshot) }
    }

    /// Production's intent engine over the store, on the unit's manual clock.
    func engine() throws -> IntentEngine {
        IntentEngine(
            writer: bound.writer, readers: try bound.fixture.readers(), feed: feed, kinds: kinds,
            conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    private func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.write(bound.writer, body).value
    }

    /// Runs `body` on a fresh snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.read(try bound.fixture.readers(), body)
    }
}

/// One operation killed at a crash point and resumed.
struct HaltedRun: Sendable {
    /// The point the `halt` fired at (`name(k)`), or `nil` when the run never reached it.
    let haltedAt: String?
    /// How the operation ended.
    let outcome: IntentOutcome
    /// The journal's account of the end.
    let status: IdentityOperationStatus
    /// The requests a fresh engine sent once the operation had ended.
    let requestsAfterEnd: Int
    /// The live intents (pending, awaiting observation or parked) once it had ended.
    let liveIntentsAfterEnd: Int64
}

/// One operation run to its end without a halt.
struct SettledOperation: Sendable {
    /// How it ended.
    let outcome: IntentOutcome
    /// The journal's account of the end.
    let status: IdentityOperationStatus
}

/// The point a crash scope's `halt` fired at, recorded by its halt handler.
private final class HaltRecord: Sendable {
    /// The point as written in rules, once the halt fired.
    private let fired = Mutex<String?>(nil)

    /// Records the boundary the world died at.
    func record(_ boundary: CrashBoundary) {
        fired.withLock { $0 = boundary.point.text }
    }

    /// The point, once the halt fired.
    var point: String? {
        fired.withLock { $0 }
    }
}

/// A crash point of `resetIdentity`.
enum ResetCrashPoint: Sendable, CustomTestStringConvertible {
    /// `e2ee.afterIdentityStep(k)`.
    case identityStep(Int)
    /// `e2ee.afterCompensationStep(k)`.
    case compensationStep(Int)

    /// Every point: the thirteen journal steps and the three compensation steps.
    static let all: [ResetCrashPoint] = (1...13).map { .identityStep($0) } + (1...3).map { .compensationStep($0) }

    /// The point's name.
    var name: String {
        switch self {
        case .identityStep: "e2ee.afterIdentityStep"
        case .compensationStep: "e2ee.afterCompensationStep"
        }
    }

    /// The step it follows.
    var step: Int {
        switch self {
        case .identityStep(let k), .compensationStep(let k): k
        }
    }

    /// Whether a run reaches the point (step 13 is the journal's last commit; nothing follows it).
    var isReachable: Bool {
        switch self {
        case .identityStep(let k): k < 13
        case .compensationStep: true
        }
    }

    /// The point as written in rules.
    var testDescription: String {
        "\(name)(\(step))"
    }
}

/// Why the unit refused.
enum IdentityResetUnitError: Error {
    /// An operation ended otherwise.
    case operationDidNotSucceed(String, String)
    /// A random-key operation offered no recovery key.
    case noRecoveryKey
    /// The operation is not parked at its password prompt.
    case notWaitingForAuthentication
    /// The operation neither settled nor parked at quiescence.
    case stuck(String)
}

/// Counts the live intents.
private enum LiveIntentCount: StoreQuery {
    /// Every kind.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL (states 1 pending, 2 awaiting observation, 3 parked).
    var sql: StaticString { "SELECT count(*) FROM intent WHERE state IN (1, 2, 3)" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Mirrors account data into DC's table, as sync stores it.
private enum ResetAccountDataMirror: StoreStatement {
    /// Upserts one global document.
    case upsert
    /// Forgets the mirrored secret-storage documents before a new mirror.
    case clearSecretStorage

    /// Type and content, or none.
    typealias Bindings = ResetAccountDataBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .upsert:
            """
            INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit) VALUES (1, -1, ?1, ?2, 1, 0)
            ON CONFLICT (scope, room_nid, type) DO UPDATE SET content = excluded.content
            """
        case .clearSecretStorage:
            """
            DELETE FROM account_data WHERE scope = 1 AND (type LIKE 'm.secret_storage.%' OR type LIKE 'm.cross_signing.%'
              OR type = 'm.megolm_backup.v1' OR type = 'm.key_backup')
            """
        }
    }

    /// `e2ee`, writing DC's table as the test's stand-in for sync.
    var module: SchemaModuleID { .e2ee }
}

/// What the mirror's statements bind.
private enum ResetAccountDataBindings: SQLBindable {
    /// No parameters.
    case none
    /// A type and its content bytes.
    case typeAndContent(String, [UInt8])

    /// Binds the parameters in order.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .none:
            break
        case .typeAndContent(let type, let content):
            try type.bind(to: &cursor)
            try content.bind(to: &cursor)
        }
    }
}
