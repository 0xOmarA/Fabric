import FabricAccount
import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// EI 1.12's order of `deviceKeysPublished` before cross-signing (EI 1.28), through production's intent engine,
/// `e2ee.uploadKeys`, `e2ee.identityOperation`, `CrossSigningDriver` and `CrossSigningReadinessLoop` over a real store and
/// a server that refuses the signature of a device whose keys it does not hold: the silent bootstrap starts only once this
/// device's keys are published, an identity operation's device signature is never sent before then, a signature refused
/// while an upload may still land is a wait, and the wait ends with the upload, so an upload that fails for good never
/// holds `.serial(.accountSecurity)`. Every request parks at the in-process server until a route answers it; nothing
/// reads or waits on the time. The waits on the key upload are counted and bounded (`CountedKeyUploadWaits`) and the
/// server answers only a few signature uploads, so an operation that loops fails on a count instead of hanging.
@Suite(.scratchDirectory)
struct BootstrapDeviceSignatureTests {
    /// A fresh account whose own query read no master key while its key upload is unanswered: neither the acquisition's
    /// evaluation nor the readiness loop starts the bootstrap, and the loop writes nothing; once the server answers the
    /// upload, the loop starts it, it publishes the identity and sends exactly one signature, which the server accepts,
    /// and it ends succeeded with this device's keys on the server signed by the published self-signing key, without ever
    /// waiting for the upload. The own query that follows reads this device back as verified and the item is done.
    @Test func theSilentBootstrapStartsOnlyOnceThisDevicesKeysArePublished() async throws {
        // Arrange
        let unit = try await SigningUnit.make()
        let commits = unit.feed.subscribeToEveryCommit()
        try await unit.createDevice(requestingUpload: true)
        try await unit.ownKeysQueried()
        let acquisition = try await unit.evaluateAcquisition()
        let engine = try unit.engine()
        let loop = try unit.startReadinessLoop()

        // Act
        _ = try await engine.runUntilQuiescent()
        let loopWritesWhileHeld = SigningUnit.readinessWrites(in: commits.drain())
        let bootstrapsWhileHeld = try await unit.liveBootstraps()
        let workWhileHeld = try await unit.crossSigningRow().work
        let identityWhileHeld = unit.server.publishesMaster
        unit.server.releaseKeyUploads()
        _ = try await engine.runUntilQuiescent()
        await unit.stop(loop)
        await engine.stop()
        let item = try await unit.crossSigningRow()
        let history = try await unit.bootstrapHistory()

        // Assert
        #expect(acquisition == .awaitingUser)
        #expect(loopWritesWhileHeld == 0)
        #expect(bootstrapsWhileHeld == 0)
        #expect(workWhileHeld == BootstrapWork.none)
        #expect(!identityWhileHeld)
        guard case .succeeded(let bootstrap) = history else {
            Issue.record("no bootstrap succeeded, got \(history)")
            return
        }
        #expect(try await unit.status(of: bootstrap) == .ended(.succeeded))
        #expect(unit.server.signatureUploads == [DeviceSignatureUpload(device: unit.own.device.rawValue, refused: false)])
        #expect(try unit.serverSignatureOfThisDevice() == .valid)
        #expect(unit.progress.deviceKeyWaits == 0)
        #expect(item.state == .done)
        #expect(try await unit.liveBootstraps() == 0)
    }

    /// The server refuses this device's keys (`400 M_INVALID_PARAM`), so they stay unpublished while `e2ee.uploadKeys`
    /// waits its pause before a new batch. No bootstrap starts meanwhile: no identity is published that this device could
    /// not be signed by, nothing is signed, and no identity operation holds `.serial(.accountSecurity)`; the item stays
    /// pending with no work. Once the server stores keys again, the upload a minute later publishes them.
    @Test func aRefusedKeyUploadStartsNoBootstrapAndIsTriedAgain() async throws {
        // Arrange
        let unit = try await SigningUnit.make()
        try await unit.createDevice(requestingUpload: true)
        try await unit.ownKeysQueried()
        _ = try await unit.evaluateAcquisition()
        let engine = try unit.engine()
        let loop = try unit.startReadinessLoop()
        _ = try await engine.runUntilQuiescent()

        // Act
        unit.server.rejectKeyUploads()
        _ = try await engine.runUntilQuiescent()
        let statesAfterRefusal = try await unit.keyUploadStates()
        let deviceKeysAfterRefusal = try await unit.deviceKeysState()
        let item = try await unit.crossSigningRow()
        let liveAfterRefusal = try await unit.liveBootstraps()
        let masterAfterRefusal = unit.server.publishesMaster
        let signaturesAfterRefusal = unit.server.signatureUploads
        let historyAfterRefusal = try await unit.bootstrapHistory()
        unit.server.storeKeyUploads()
        await unit.time.advance(by: UploadKeysKind.firstRefusalPause)
        _ = try await engine.runUntilQuiescent()
        let deviceKeysAtTheEnd = try await unit.deviceKeysState()
        await unit.stop(loop)
        await engine.stop()

        // Assert
        #expect(statesAfterRefusal == [.pending])
        #expect(deviceKeysAfterRefusal == .found(.uploading))
        #expect(!masterAfterRefusal)
        #expect(signaturesAfterRefusal == [])
        #expect(historyAfterRefusal == .neverSucceeded)
        #expect(liveAfterRefusal == 0)
        #expect(item.state == .pending)
        #expect(item.work == BootstrapWork.none)
        #expect(deviceKeysAtTheEnd == .found(.published))
    }

    /// An identity operation started before this device's keys are published (the user's `resetIdentity` or
    /// `adoptIdentity`, or a bootstrap an earlier build started) publishes the identity and confirms it, then sends nothing
    /// while the upload is held: its signature phase waits once. Once the server answers the upload it sends exactly one
    /// signature, which the server accepts, and the bootstrap ends succeeded with this device's keys on the server carrying
    /// a valid signature by the published self-signing key.
    @Test func theDeviceSignatureWaitsForTheKeyUploadThenIsSentOnce() async throws {
        // Arrange
        let unit = try await SigningUnit.make()
        try await unit.createDevice(requestingUpload: true)
        let bootstrap = try await unit.startBootstrap()
        let engine = try unit.engine()
        let signatureStep = try JournalStepNumber(4)

        // Act
        _ = try await engine.runUntilQuiescent()
        let uploadsWhileHeld = unit.server.signatureUploads
        let statusWhileHeld = try await unit.status(of: bootstrap)
        let keysWhileHeld = try await unit.deviceKeysState()
        unit.server.releaseKeyUploads()
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
        let uploads = unit.server.signatureUploads
        let status = try await unit.status(of: bootstrap)

        // Assert
        #expect(unit.server.publishesMaster)
        #expect(uploadsWhileHeld == [])
        #expect(statusWhileHeld == .running(signatureStep))
        #expect(keysWhileHeld == .found(.uploading))
        #expect(uploads == [DeviceSignatureUpload(device: unit.own.device.rawValue, refused: false)])
        #expect(status == .ended(.succeeded))
        #expect(unit.progress.deviceKeyWaits == 1)
        #expect(try await unit.deviceKeysState() == .found(.published))
        #expect(try unit.serverSignatureOfThisDevice() == .valid)
        #expect(try await unit.liveBootstraps() == 0)
    }

    /// The bootstrap stands at its signature request with this device's keys not yet published, as the build before this
    /// change left it (it planned the signature without waiting for them), and the server holds no keys for the device:
    /// it refuses the signature, and since the key upload is still live the bootstrap waits once instead of ending. Once
    /// the server answers the upload, the bootstrap signs again, the server accepts, and it ends succeeded with this device
    /// signed by the published self-signing key.
    @Test func aSignatureRefusedBeforeTheKeysArePublishedWaitsAndSignsOnceTheyLand() async throws {
        // Arrange
        let unit = try await SigningUnit.make()
        try await unit.createDevice(requestingUpload: true)
        let bootstrap = try await unit.startBootstrap()
        let first = try unit.engine()
        _ = try await first.runUntilQuiescent()
        await first.stop()
        try await unit.persistSignatureRequest(of: bootstrap)
        let before = unit.server.signatureUploads.count
        let waitsBefore = unit.progress.deviceKeyWaits
        let engine = try unit.engine()
        let signatureStep = try JournalStepNumber(4)

        // Act
        _ = try await engine.runUntilQuiescent()
        let uploadsWhileHeld = Array(unit.server.signatureUploads.dropFirst(before))
        let statusWhileHeld = try await unit.status(of: bootstrap)
        let liveWhileHeld = try await unit.liveBootstraps()
        unit.server.releaseKeyUploads()
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
        let uploads = Array(unit.server.signatureUploads.dropFirst(before))
        let status = try await unit.status(of: bootstrap)

        // Assert
        let device = unit.own.device.rawValue
        #expect(uploadsWhileHeld == [DeviceSignatureUpload(device: device, refused: true)])
        #expect(statusWhileHeld == .running(signatureStep))
        #expect(liveWhileHeld == 1)
        #expect(uploads == [DeviceSignatureUpload(device: device, refused: true), DeviceSignatureUpload(device: device, refused: false)])
        #expect(status == .ended(.succeeded))
        #expect(unit.progress.deviceKeyWaits - waitsBefore == 1)
        #expect(try unit.serverSignatureOfThisDevice() == .valid)
        #expect(try await unit.liveBootstraps() == 0)
    }

    /// An identity operation waits at its signature phase for a held key upload, and a second one is queued behind it on
    /// `.serial(.accountSecurity)`. The server then refuses the keys: the upload is not over, it waits its pause, so the
    /// operation keeps waiting and sends no signature for keys the server does not hold. Once the server stores keys
    /// again, the upload a minute later publishes them, and the operation signs this device and ends succeeded.
    @Test func aSignatureWaitOutlivesARefusedKeyUploadAndSignsOnceTheKeysAreStored() async throws {
        // Arrange
        let unit = try await SigningUnit.make()
        try await unit.createDevice(requestingUpload: true)
        let waiting = try await unit.startBootstrap()
        _ = try await unit.startBootstrap()
        let engine = try unit.engine()
        _ = try await engine.runUntilQuiescent()
        let waitingBefore = try await unit.status(of: waiting)

        // Act
        unit.server.rejectKeyUploads()
        _ = try await engine.runUntilQuiescent()
        let statesAfterRefusal = try await unit.keyUploadStates()
        let waitingAfterRefusal = try await unit.status(of: waiting)
        let signaturesAfterRefusal = unit.server.signatureUploads
        unit.server.storeKeyUploads()
        await unit.time.advance(by: UploadKeysKind.firstRefusalPause)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()

        // Assert
        #expect(waitingBefore == .running(try JournalStepNumber(4)))
        #expect(statesAfterRefusal == [.pending])
        #expect(waitingAfterRefusal == .running(try JournalStepNumber(4)))
        #expect(signaturesAfterRefusal == [])
        #expect(try await unit.deviceKeysState() == .found(.published))
        #expect(try await unit.status(of: waiting) == .ended(.succeeded))
        #expect(unit.server.signatureUploads.first == DeviceSignatureUpload(device: unit.own.device.rawValue, refused: false))
        #expect(try unit.serverSignatureOfThisDevice() == .valid)
    }

    /// This device's keys are published and the server holds them, but it refuses the signature anyway: the refusal is
    /// no wait for the keys, so the bootstrap ends `deviceSignatureNotVisible` after exactly one signature upload, without
    /// waiting on the key upload.
    @Test func aRefusedSignatureOfPublishedKeysEndsTheOperationAfterOneUpload() async throws {
        // Arrange
        let unit = try await SigningUnit.make(holdingKeyUploads: false, refusingEverySignature: true)
        try await unit.createDevice(requestingUpload: true)
        let engine = try unit.engine()
        _ = try await engine.runUntilQuiescent()
        let keys = try await unit.deviceKeysState()

        // Act
        let bootstrap = try await unit.startBootstrap()
        _ = try await engine.runUntilQuiescent()
        await engine.stop()

        // Assert
        #expect(keys == .found(.published))
        #expect(unit.server.deviceKeys(of: unit.own.device) != nil)
        #expect(unit.server.signatureUploads == [DeviceSignatureUpload(device: unit.own.device.rawValue, refused: true)])
        #expect(try await unit.status(of: bootstrap) == .ended(.deviceSignatureNotVisible))
        #expect(unit.progress.deviceKeyWaits == 0)
        #expect(try await unit.liveBootstraps() == 0)
    }
}

/// One account store with the key upload, device-list and identity-operation kinds registered, all sending to one
/// `DeviceSigningServer`, with production's cross-signing driver and readiness loop at hand.
private struct SigningUnit {
    /// The store and its writer.
    let bound: BoundStore
    /// The writer's change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// This device.
    let own: OwnDevice
    /// The clocks and tracked activity of the engine, the loop and the waits.
    let time: ManualTimeSource
    /// The server.
    let server: DeviceSigningServer
    /// Production's waits of the identity operations, the key-upload ones counted.
    let progress: CountedKeyUploadWaits

    /// A fresh store for `@alice:fabric.test` on `ALICEDEVICE` whose kinds send to a server that holds key uploads when
    /// `holdingKeyUploads` and refuses every signature when `refusingEverySignature`.
    static func make(holdingKeyUploads: Bool = true, refusingEverySignature: Bool = false) async throws -> SigningUnit {
        let fixture = try await CryptoStore.fresh()
        let feed = ChangeFeed()
        let writer = try await fixture.writer(feed: feed)
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in try RawBinding.insert(in: &txn) }
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: fixture.store.account)
        let time = ManualTimeSource()
        let server = DeviceSigningServer(
            time: ManualTimeSource(), user: own.user, holdingKeyUploads: holdingKeyUploads, refusingEverySignature: refusingEverySignature)
        let sender = server.home.sender(time: time.timeSource)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: OpenCustody()))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        let progress = CountedKeyUploadWaits(BackupRowWaiter(readers: try fixture.readers(), feed: feed, time: time.timeSource))
        let context = IdentityOperationContext(
            device: own, sender: sender,
            editing: SharedDocumentSecretEditor(editor: SharedDocumentEditor(account: own.user, accountKey: own.account, sender: sender), device: own.device),
            backupJobs: BackupJobs(), progress: progress, creator: IntentCreator(kinds: kinds))
        try kinds.register(IdentityOperationsKind(context: context))
        return SigningUnit(
            bound: BoundStore(fixture: fixture, writer: writer), feed: feed, kinds: kinds, own: own, time: time, server: server, progress: progress)
    }

    /// Creates this device's Olm account (its device keys unpublished), with the first key upload asked for when
    /// `requestingUpload`, as login does.
    func createDevice(requestingUpload: Bool) async throws {
        let own = own
        let keys = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        let account = try DeviceIdentity.generate(for: own)
        try await write { txn throws(StoreFailure) in
            if requestingUpload {
                _ = try keys.createAccount(for: own, in: &txn)
            } else {
                try OlmAccountStore.create(account, in: &txn)
            }
        }
    }

    /// Records an own `/keys/query` answer listing no master key and no device, as the device-list query applies it.
    func ownKeysQueried() async throws {
        let own = own
        let creator = IntentCreator(kinds: kinds)
        try await write { txn throws(StoreFailure) in
            _ = try DeviceTracker(creator: creator).track([own.user], in: &txn)
            let issued = try TrackedUserStore.pendingQueries(limit: 10, in: txn)
            let result = DeviceKeysQueryResult(failedServers: [], devices: [own.user: [:]], masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
            _ = try DeviceQueryApplication.apply(result, to: issued, validation: .never, in: &txn)
        }
    }

    /// The acquisition's evaluation with production's device-key and cross-signing drivers, as a member owner's first
    /// transaction runs it; returns where `crossSigningReady` stands.
    func evaluateAcquisition() async throws -> BootstrapStanding {
        let drivers = BootstrapDrivers([
            DeviceKeysDriver(keys: KeyMaintenance(creator: IntentCreator(kinds: kinds))),
            CrossSigningDriver(own: own, operations: IdentityOperations(kinds: kinds), material: .generate()),
        ])
        let checklist = try await write { txn throws(StoreFailure) in try DeviceBootstrap.evaluate(with: drivers, in: &txn) }
        return checklist[.crossSigningReady]
    }

    /// Starts production's readiness loop as a tracked task of the unit's activity.
    func startReadinessLoop() throws -> Task<Void, Never> {
        let loop = CrossSigningReadinessLoop(
            writer: bound.writer, readers: try bound.fixture.readers(), feed: feed, own: own, kinds: kinds, context: { Self.commitContext })
        let liveness = LivenessReporter(loop: CrossSigningReadinessLoop.name)
        return time.activity.root("test.crossSigningReadiness") { _ = try? await loop.run(liveness: liveness) }
    }

    /// Stops the loop `task` and waits for it to end.
    func stop(_ task: Task<Void, Never>) async {
        task.cancel()
        await task.value
    }

    /// Starts a bootstrap directly, as an identity operation started before this device's keys are published; returns
    /// its ID.
    func startBootstrap() async throws -> IntentID {
        let operations = IdentityOperations(kinds: kinds)
        let prepared = try PreparedIdentityOperation.bootstrapCrossSigning()
        return try await write { txn throws(StoreFailure) in try operations.start(prepared, in: &txn) }
    }

    /// Production's intent engine over the store, on the unit's manual clock.
    func engine() throws -> IntentEngine {
        IntentEngine(
            writer: bound.writer, readers: try bound.fixture.readers(), feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)
    }

    /// Puts the bootstrap `id`, which waits at its signature phase, back as the build before this change persisted it
    /// there: the signature over the stored device keys planned (by the self-signing key its journal holds) and its
    /// request the next step, whatever the device keys' publication. The row is written by production's intent creation;
    /// only its step is set by hand.
    func persistSignatureRequest(of id: IntentID) async throws {
        let own = own
        let kinds = kinds
        let signing = try await read { snapshot throws(StoreFailure) -> IdentityOperationPayload? in
            guard case .found(let waiting) = try IntentRecords.payload(of: id, as: IdentityOperationsKind.self, in: snapshot),
                case .crossSigning(let seeds) = try IdentityJournal.material(of: id, in: snapshot),
                case .found(let account) = try OlmAccountStore.account(in: snapshot)
            else {
                return nil
            }
            let signature = try lifted { () throws(IdentitySigningError) -> DeviceSignature in
                try IdentitySigning.deviceSignature(of: own, deviceKeys: account.deviceKeys, selfSigning: seeds.selfSigning)
            }
            return waiting.at(.signing(signature))
        }
        let payload = try #require(signing, "the bootstrap is not waiting at its signature phase")
        try await write { txn throws(StoreFailure) in
            try txn.execute(PersistedIntentRow.delete, id.bytes, effect: .bookkeeping)
            _ = try IntentCreator(kinds: kinds).insert(
                NewIntent<IdentityOperationsKind>(
                    id: id, payload: payload, key: IdempotencyKey(kind: IdentityOperationsKind.id, natural: id.bytes), source: .internalWork,
                    dependencies: [], trace: TraceID.random()),
                in: &txn)
            try txn.execute(PersistedIntentRow.atSignatureRequest, id.bytes, effect: .bookkeeping)
        }
    }

    /// Where the bootstrap `id` stands, as its journal says.
    func status(of id: IntentID) async throws -> IdentityOperationStatus {
        try await read { snapshot throws(StoreFailure) in try IdentityOperations.status(of: id, in: snapshot) }
    }

    /// The store's succeeded bootstrap, if any.
    func bootstrapHistory() async throws -> BootstrapHistory {
        try await read { snapshot throws(StoreFailure) in try IdentityOperations.succeededBootstrap(in: snapshot) }
    }

    /// How far this device's keys got towards the server.
    func deviceKeysState() async throws -> DeviceKeysStateRead {
        try await read { snapshot throws(StoreFailure) in try OlmAccountStore.deviceKeysState(in: snapshot) }
    }

    /// The state of every `e2ee.uploadKeys` row (failed ones are kept), oldest first.
    func keyUploadStates() async throws -> [IntentState?] {
        try await read { snapshot throws(StoreFailure) in
            try snapshot.query(IntentStates.ofKind, UploadKeysKind.id.rawValue).map(IntentState.init(rawValue:))
        }
    }

    /// The `crossSigningReady` row.
    func crossSigningRow() async throws -> FabricAccount.BootstrapRow {
        let row = try await read { snapshot throws(StoreFailure) in
            try DeviceBootstrap.rows(in: snapshot).first { $0.item == .crossSigningReady }
        }
        return try #require(row, "the checklist holds no crossSigningReady row")
    }

    /// The live identity operations (pending, awaiting observation or parked).
    func liveBootstraps() async throws -> Int64 {
        try await read { snapshot throws(StoreFailure) in
            try snapshot.query(LiveOperations.ofKind, IdentityOperationsKind.id.rawValue).first ?? 0
        }
    }

    /// The readiness loop's writes among `records`.
    static func readinessWrites(in records: [CommitRecord]) -> Int {
        records.filter { record in
            guard case .job(let job, _) = record.origin else {
                return false
            }
            return job == JobName("runtime.crossSigningReadiness")
        }.count
    }

    /// Whether this device's keys as the server holds them carry a signature by the published self-signing key that
    /// verifies over the object's canonical bytes.
    func serverSignatureOfThisDevice() throws -> SignatureCheck {
        let selfSigning = try #require(server.selfSigningKey, "no identity was published")
        let stored = try #require(server.deviceKeys(of: own.device), "the server holds no keys for this device")
        let object = try DeviceKeysObject(json: try JSONDocument.parse(stored.encoded()).root)
        guard case .object(let signers)? = stored.field("signatures"), case .object(let byKey)? = signers[JSONKey(own.user.rawValue)],
            case .string(let text)? = byKey[JSONKey("ed25519:\(selfSigning)")]
        else {
            return .invalid
        }
        return try Ed25519PublicKey(base64: selfSigning).verifies(try Ed25519Signature(base64: text), over: try object.signedBytes())
    }

    /// The commit context of the loop's writes: an instant of a manual clock, since nothing here reads the time.
    static var commitContext: CommitContext {
        let now = ManualClock().continuousInstant
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.write(bound.writer, body).value
    }

    /// Runs `body` on a fresh snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.read(try bound.fixture.readers(), body)
    }
}

/// The hand-written part of a persisted operation's row.
private enum PersistedIntentRow: StoreStatement {
    /// Removes the row, so production's creation writes it again with another payload.
    case delete
    /// Moves the row to its signature request.
    case atSignatureRequest

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .delete: "DELETE FROM intent WHERE intent_id = ?"
        case .atSignatureRequest: "UPDATE intent SET step = 'sign' WHERE intent_id = ?"
        }
    }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// The states of one kind's rows.
private enum IntentStates: StoreQuery {
    /// By kind, oldest first.
    case ofKind

    /// The kind identifier.
    typealias Bindings = String
    /// The state code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT state FROM intent WHERE kind = ? ORDER BY created_commit, intent_id" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Counts the live intents of one kind.
private enum LiveOperations: StoreQuery {
    /// By kind.
    case ofKind

    /// The kind identifier.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL (states 1 pending, 2 awaiting observation, 3 parked).
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = ? AND state IN (1, 2, 3)" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
