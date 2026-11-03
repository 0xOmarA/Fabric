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

/// EI 1.12's order of `deviceKeysPublished` before the silent bootstrap's device signature (EI 1.28), through production's
/// intent engine, `e2ee.uploadKeys` and `e2ee.identityOperation` over a real store and a server that refuses the signature
/// of a device whose keys it does not hold: the signature is never sent before this device's keys are published, and a
/// signature refused while they are not is a wait, so the bootstrap still ends succeeded with this device signed once
/// they land. Every request parks at the in-process server until a route answers it; nothing reads or waits on the time.
@Suite(.scratchDirectory)
struct BootstrapDeviceSignatureTests {
    /// A fresh account: the key upload has not been answered when the bootstrap starts. The bootstrap publishes the
    /// identity and confirms it, then sends nothing while the upload is held; once the server answers the upload it sends
    /// exactly one signature, which the server accepts, and the bootstrap ends succeeded with this device's keys on the
    /// server carrying a valid signature by the published self-signing key.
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
        #expect(try await unit.deviceKeysState() == .found(.published))
        #expect(try unit.serverSignatureOfThisDevice() == .valid)
        #expect(try await unit.liveBootstraps() == 0)
    }

    /// The bootstrap stands at its signature request with this device's keys not yet published, as the build before this
    /// change left it (it planned the signature without waiting for them), and the server holds no keys for the device:
    /// it refuses the signature, and the bootstrap waits instead of ending. Once the server answers the key upload, the
    /// bootstrap signs again, the server accepts, and it ends succeeded with this device signed by the published
    /// self-signing key.
    @Test func aSignatureRefusedBeforeTheKeysArePublishedWaitsAndSignsOnceTheyLand() async throws {
        // Arrange
        let unit = try await SigningUnit.make()
        try await unit.createDevice(requestingUpload: false)
        let bootstrap = try await unit.startBootstrap()
        let first = try unit.engine()
        _ = try await first.runUntilQuiescent()
        await first.stop()
        try await unit.persistSignatureRequest(of: bootstrap)
        try await unit.requestKeyUpload()
        let before = unit.server.signatureUploads.count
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
        #expect(try unit.serverSignatureOfThisDevice() == .valid)
        #expect(try await unit.liveBootstraps() == 0)
    }
}

/// One account store with the key upload, device-list and identity-operation kinds registered, all sending to one
/// `DeviceSigningServer` that holds key uploads until the test releases them.
private struct SigningUnit {
    /// The store and its writer.
    let bound: BoundStore
    /// The writer's change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// This device.
    let own: OwnDevice
    /// The clocks and tracked activity of the engine and the waits.
    let time: ManualTimeSource
    /// The server.
    let server: DeviceSigningServer

    /// A fresh store for `@alice:fabric.test` on `ALICEDEVICE` whose kinds send to a server holding key uploads.
    static func make() async throws -> SigningUnit {
        let fixture = try await CryptoStore.fresh()
        let feed = ChangeFeed()
        let writer = try await fixture.writer(feed: feed)
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in try RawBinding.insert(in: &txn) }
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: fixture.store.account)
        let time = ManualTimeSource()
        let server = DeviceSigningServer(time: ManualTimeSource(), user: own.user, holdingKeyUploads: true)
        let sender = server.home.sender(time: time.timeSource)
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: OpenCustody()))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        let context = IdentityOperationContext(
            device: own, sender: sender,
            editing: SharedDocumentSecretEditor(editor: SharedDocumentEditor(account: own.user, accountKey: own.account, sender: sender)),
            backupJobs: BackupJobs(), progress: BackupRowWaiter(readers: try fixture.readers(), feed: feed, time: time.timeSource),
            creator: IntentCreator(kinds: kinds))
        try kinds.register(IdentityOperationsKind(context: context))
        return SigningUnit(bound: BoundStore(fixture: fixture, writer: writer), feed: feed, kinds: kinds, own: own, time: time, server: server)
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

    /// Asks for the key upload that carries the device keys.
    func requestKeyUpload() async throws {
        let keys = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        try await write { txn throws(StoreFailure) in _ = try keys.requestUpload(.replenish(.asNeeded), in: &txn) }
    }

    /// Starts the silent bootstrap, as `CrossSigningDriver` does for an account with no master key; returns its ID.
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

    /// How far this device's keys got towards the server.
    func deviceKeysState() async throws -> DeviceKeysStateRead {
        try await read { snapshot throws(StoreFailure) in try OlmAccountStore.deviceKeysState(in: snapshot) }
    }

    /// The live identity operations (pending, awaiting observation or parked).
    func liveBootstraps() async throws -> Int64 {
        try await read { snapshot throws(StoreFailure) in
            try snapshot.query(LiveOperations.ofKind, IdentityOperationsKind.id.rawValue).first ?? 0
        }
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
