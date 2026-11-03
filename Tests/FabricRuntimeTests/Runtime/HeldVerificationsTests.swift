import FabricAccount
import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// EI 1.12's `heldVerificationsSigned` over a real store (PLAN W12.5): production's `DeviceBootstrap.evaluate` seeds it
/// in a store from before it existed; `HeldVerifications` finds the verified pins of other users the current
/// user-signing key has not signed, waits while the device does not hold that key, and counts a refused signature as
/// handled until one of its two keys changes; and `CrossSigningReadinessLoop` returns a done item to `pending` and starts
/// its upload once a verified pin lacks the signature.
@Suite(.scratchDirectory)
struct HeldVerificationsTests {
    /// The checked-in `account` fixture of the first release holds a checklist without the item; production's evaluation
    /// over it (after the schema steps) adds the item as pending and leaves the items the fixture recorded as they were.
    @Test func aStoreFromBeforeHeldVerificationsSignedGetsItPending() async throws {
        // Arrange
        let store = try CryptoStore.copyOfFixture(AccountModule.id, .first)
        let before = try await CryptoStore.read(try store.readers()) { (snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [FabricAccount.BootstrapRow] in try DeviceBootstrap.rows(in: snapshot) }
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        let own = OwnDevice(user: try UserId("@fixture:example.org"), device: try DeviceId("FIXTUREDEV"), account: store.store.account)
        let drivers = BootstrapDrivers([HeldVerificationsDriver(own: own, creator: IntentCreator(kinds: IntentKindRegistry()))])

        // Act
        let checklist = try await CryptoStore.write(writer) { txn throws(StoreFailure) in try DeviceBootstrap.evaluate(with: drivers, in: &txn) }.value
        let after = try await CryptoStore.read(try store.readers()) { (snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [FabricAccount.BootstrapRow] in try DeviceBootstrap.rows(in: snapshot) }
        await writer.release()

        // Assert
        #expect(!before.contains { $0.item == .heldVerificationsSigned })
        #expect(!before.isEmpty)
        #expect(after.first { $0.item == .heldVerificationsSigned }?.state == .pending)
        #expect(checklist[.heldVerificationsSigned] == .awaitingUser)
        for row in before {
            #expect(after.first { $0.item == row.item }?.state == row.state, "\(row.item)")
        }
    }

    /// A verified pin of another user whose master key carries no signature of ours: while this device does not hold the
    /// account's user-signing key the item waits, and once it holds the key the pin is to be signed.
    @Test func aVerifiedPinWaitsForTheUserSigningKeyThenNeedsItsSignature() async throws {
        // Arrange
        let unit = try await HeldUnit.make()
        try await unit.publishOwnIdentity()
        try await unit.peerVerified(signedBy: nil)

        // Act
        let withoutKey = try await unit.standing()
        try await unit.holdUserSigningKey()
        let withKey = try await unit.standing()

        // Assert
        #expect(withoutKey == .keyNotHeld)
        guard case .unsigned(let pins) = withKey else {
            Issue.record("the verified pin is not to be signed: \(withKey)")
            return
        }
        #expect(pins.map(\.user) == [unit.peer.user])
        #expect(pins.first?.signer == unit.userSigning.publicKey)
    }

    /// A pin signed by the current user-signing key is handled; one signed only by an older user-signing key (an
    /// identity reset) is to be signed again.
    @Test func aSignatureCountsOnlyWhenTheCurrentUserSigningKeyMadeIt() async throws {
        // Arrange
        let signed = try await HeldUnit.make()
        try await signed.publishOwnIdentity()
        try await signed.holdUserSigningKey()
        try await signed.peerVerified(signedBy: signed.userSigning)
        let reset = try await HeldUnit.make()
        try await reset.publishOwnIdentity()
        try await reset.holdUserSigningKey()
        try await reset.peerVerified(signedBy: try Ed25519PrivateKey.generate())

        // Act
        let current = try await signed.standing()
        let older = try await reset.standing()

        // Assert
        #expect(current == .signed)
        guard case .unsigned = older else {
            Issue.record("a signature by another key counted: \(older)")
            return
        }
    }

    /// A refusal recorded for the pin's master key under our user-signing key makes the pin handled; a refusal under
    /// another signer, or for another master key, does not.
    @Test func aRefusalIsHandledUntilOneOfItsKeysChanges() async throws {
        // Arrange
        let unit = try await HeldUnit.make()
        try await unit.publishOwnIdentity()
        try await unit.holdUserSigningKey()
        try await unit.peerVerified(signedBy: nil)
        guard case .unsigned(let pins) = try await unit.standing(), let pin = pins.first else {
            Issue.record("the pin is not to be signed")
            return
        }
        let otherSigner = HeldPin(user: pin.user, masterKey: pin.masterKey, signer: try Ed25519PrivateKey.generate().publicKey)

        // Act
        try await unit.write { txn throws(StoreFailure) in try HeldVerifications.recordRefusal(otherSigner, in: &txn) }
        let afterOtherSigner = try await unit.standing()
        try await unit.write { txn throws(StoreFailure) in try HeldVerifications.recordRefusal(pin, in: &txn) }
        let afterRefusal = try await unit.standing()

        // Assert
        guard case .unsigned = afterOtherSigner else {
            Issue.record("a refusal under another signer counted: \(afterOtherSigner)")
            return
        }
        #expect(afterRefusal == .signed)
    }

    /// The item is done; then a verified pin without our signature appears (a verification made before the key was held,
    /// a salvaged pin): production's readiness loop returns the item to `pending` in its first pass and starts one
    /// `e2ee.uploadSignatures` for the pin, which the item records.
    @Test func theLoopReturnsADoneItemToPendingAndStartsTheUpload() async throws {
        // Arrange
        let unit = try await HeldUnit.make()
        try await unit.publishOwnIdentity()
        try await unit.holdUserSigningKey()
        try await unit.write { txn throws(StoreFailure) in
            try DeviceBootstrap.seed(in: &txn)
            try DeviceBootstrap.record(.crossSigningReady, as: .done, in: &txn)
            try DeviceBootstrap.record(.heldVerificationsSigned, as: .done, in: &txn)
        }
        try await unit.peerVerified(signedBy: nil)

        // Act
        try await unit.runLoopOnce()
        let row = try await unit.heldRow()
        let uploads = try await unit.uploadIntents()

        // Assert
        #expect(row?.state == .pending)
        #expect(uploads == 1)
        guard case .running = row?.work else {
            Issue.record("the item records no upload: \(String(describing: row))")
            return
        }
    }

    /// Two verified pins wait on the signature lane, Bob's at its head, and Bob resets his identity before his upload
    /// runs: production's engine ends Bob's moot upload succeeded without sending it or recording a refusal, so Carol's
    /// upload behind it runs (the server refuses it, which records her refusal) and nothing is left to sign.
    @Test func aHeldPinWhosePeerResetWhileItWaitedDoesNotHoldTheSignatureLane() async throws {
        // Arrange
        let unit = try await HeldUnit.make(sender: ForbiddingServer())
        try await unit.publishOwnIdentity()
        try await unit.holdUserSigningKey()
        try await unit.peerVerified(signedBy: nil)
        try await unit.peerVerified(unit.other, signedBy: nil)
        let uploads = try await unit.startSigning(try await unit.unsignedPins())
        try await unit.peerResets()

        // Act
        let outcomes = try await unit.outcomes(of: uploads)
        let refusals = try await unit.refusals()
        let standing = try await unit.standing()

        // Assert
        #expect(uploads.count == 2)
        #expect(outcomes == [.succeeded, .succeeded])
        #expect(refusals == 1)
        #expect(standing == .signed)
    }

    /// A verified pin's upload waits on the signature lane and we reset our identity before it runs: production's engine
    /// ends it succeeded without an upload, so the re-signing with the new user-signing key that the item starts behind
    /// it runs (the server refuses it, which records the refusal under the new key) and nothing is left to sign.
    @Test func aHeldPinWhoseSigningKeyWasResetWhileItWaitedDoesNotHoldTheReSigning() async throws {
        // Arrange
        let unit = try await HeldUnit.make(sender: ForbiddingServer())
        try await unit.publishOwnIdentity()
        try await unit.holdUserSigningKey()
        try await unit.peerVerified(signedBy: nil)
        let first = try await unit.startSigning(try await unit.unsignedPins())
        try await unit.ownIdentityResets()
        let resigning = try await unit.startSigning(try await unit.unsignedPins())

        // Act
        let outcomes = try await unit.outcomes(of: first + resigning)
        let refusals = try await unit.refusals()
        let standing = try await unit.standing()

        // Assert
        #expect(first.count == 1)
        #expect(resigning.count == 1)
        #expect(outcomes == [.succeeded, .succeeded])
        #expect(refusals == 1)
        #expect(standing == .signed)
    }
}

/// One account store with the upload kind registered, an own identity and a peer to verify.
private struct HeldUnit {
    /// The store and its writer.
    let bound: BoundStore
    /// The clocks and tracked activity of the verification service and the intent engine.
    let time: ManualTimeSource
    /// The writer's feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// This device.
    let own: OwnDevice
    /// Our master key.
    let master: Ed25519PrivateKey
    /// Our user-signing key.
    let userSigning: Ed25519PrivateKey
    /// The peer's identity.
    let peer: PeerIdentity
    /// A second peer's identity.
    let other: PeerIdentity

    /// A fresh store for `@alice:fabric.test` on `ALICEDEVICE`, whose kinds send through `sender` (by default they reach
    /// no server); the verification service's homeserver clock and the share waits run on a manual source nothing
    /// advances.
    static func make(sender: any RequestSender = UnreachableServer()) async throws -> HeldUnit {
        let fixture = try await CryptoStore.fresh()
        let feed = ChangeFeed()
        let lease = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: .empty, sealing: fixture.keys, feed: feed)
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in try RawBinding.insert(in: &txn) }
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: fixture.store.account)
        var kinds = IntentKindRegistry()
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        let creator = IntentCreator(kinds: kinds)
        let time = ManualTimeSource()
        let homeserverClock = ObservedHomeserverClock(continuous: time.continuous)
        let flows = VerificationService(
            device: own, creator: creator, clock: homeserverClock, room: UnavailableRoomTransport(),
            release: BlockedSendRelease(
                context: EncryptionContext(
                    device: own, facts: DataCoreRoomFacts(account: own.user), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: homeserverClock, time: time.timeSource),
                kinds: kinds))
        try kinds.register(UploadSignaturesKind(device: own, sender: sender, flows: flows, creator: creator))
        return HeldUnit(
            bound: BoundStore(fixture: fixture, writer: writer), time: time, feed: feed, kinds: kinds, own: own, master: try Ed25519PrivateKey.generate(),
            userSigning: try Ed25519PrivateKey.generate(), peer: PeerIdentity(user: try UserId("@bob:fabric.test"), master: try Ed25519PrivateKey.generate()),
            other: PeerIdentity(user: try UserId("@carol:fabric.test"), master: try Ed25519PrivateKey.generate()))
    }

    /// Stores our master and user-signing keys as the own `/keys/query` lists them (the user-signing key signed by the
    /// master).
    func publishOwnIdentity() async throws {
        let user = own.user
        let masterObject = try Self.object(user: user, usage: "master", key: master.publicKey, signatures: [])
        let userSigningObject = try Self.object(user: user, usage: "user_signing", key: userSigning.publicKey, signatures: [ObjectSigner(owner: user, key: master)])
        try await write { txn throws(StoreFailure) in
            try CrossSigningKeys.store(
                ListedCrossSigningKeys(master: masterObject, selfSigning: nil, userSigning: userSigningObject), of: user, nid: try txn.intern(user), in: &txn)
        }
    }

    /// Stores our user-signing private key, as a self-verification's secret does.
    func holdUserSigningKey() async throws {
        let material = try PrivateKeyMaterial(userSigning.seed)
        let publicKey = userSigning.publicKey.bytes
        try await write { txn throws(StoreFailure) in
            try PrivateKeyStore.store(material, as: .userSigning, publicKey: publicKey, source: .secretShare, in: &txn)
        }
    }

    /// Stores the peer's master key (or `someone`'s), signed by `signer` when given as one of our user-signing keys, and
    /// pins it verified.
    func peerVerified(_ someone: PeerIdentity? = nil, signedBy signer: Ed25519PrivateKey?) async throws {
        let peer = someone ?? peer
        let object = try Self.object(user: peer.user, usage: "master", key: peer.master.publicKey, signatures: signer.map { [ObjectSigner(owner: own.user, key: $0)] } ?? [])
        let master = peer.master.publicKey
        try await write { txn throws(StoreFailure) in
            let nid = try txn.intern(peer.user)
            try CrossSigningKeys.store(ListedCrossSigningKeys(master: object, selfSigning: nil, userSigning: nil), of: peer.user, nid: nid, in: &txn)
            _ = try IdentityPins.observe(peer.user, nid: nid, in: &txn)
            _ = try IdentityPins.markVerified(peer.user, master: master, in: &txn)
        }
    }

    /// The peer resets their identity: `/keys/query` lists a new master key, which turns the verified pin
    /// `verifiedThenChanged`.
    func peerResets() async throws {
        let peer = peer
        let object = try Self.object(user: peer.user, usage: "master", key: try Ed25519PrivateKey.generate().publicKey, signatures: [])
        try await write { txn throws(StoreFailure) in
            let nid = try txn.intern(peer.user)
            try CrossSigningKeys.store(ListedCrossSigningKeys(master: object, selfSigning: nil, userSigning: nil), of: peer.user, nid: nid, in: &txn)
            _ = try IdentityPins.observe(peer.user, nid: nid, in: &txn)
        }
    }

    /// We reset our identity: a new master and user-signing key are published and the new user-signing key is held.
    func ownIdentityResets() async throws {
        let user = own.user
        let master = try Ed25519PrivateKey.generate()
        let userSigning = try Ed25519PrivateKey.generate()
        let masterObject = try Self.object(user: user, usage: "master", key: master.publicKey, signatures: [])
        let userSigningObject = try Self.object(user: user, usage: "user_signing", key: userSigning.publicKey, signatures: [ObjectSigner(owner: user, key: master)])
        let material = try PrivateKeyMaterial(userSigning.seed)
        let publicKey = userSigning.publicKey.bytes
        try await write { txn throws(StoreFailure) in
            try CrossSigningKeys.store(
                ListedCrossSigningKeys(master: masterObject, selfSigning: nil, userSigning: userSigningObject), of: user, nid: try txn.intern(user), in: &txn)
            try PrivateKeyStore.store(material, as: .userSigning, publicKey: publicKey, source: .secretShare, in: &txn)
        }
    }

    /// Starts one held-pin upload per pin in `pins`, each in its own transaction and in that order, so the lane runs
    /// them in that order; returns their intents.
    func startSigning(_ pins: [HeldPin]) async throws -> [IntentID] {
        let signing = HeldVerifications(own: own, creator: IntentCreator(kinds: kinds))
        var ids: [IntentID] = []
        for pin in pins {
            if let id = try await write({ txn throws(StoreFailure) in try signing.startSigning([pin], in: &txn) }) {
                ids.append(id)
            }
        }
        return ids
    }

    /// The pins to sign now, the peer's first.
    func unsignedPins() async throws -> [HeldPin] {
        guard case .unsigned(let pins) = try await standing() else {
            return []
        }
        let peer = peer.user
        return pins.filter { $0.user == peer } + pins.filter { $0.user != peer }
    }

    /// Runs production's intent engine over the store and waits for `uploads` in order, stopping at the first that does
    /// not succeed (a failed head holds the rest of its lane, so waiting for them would never end). A succeeded row is
    /// deleted when it records, so a handle that finds no row reports it as succeeded.
    func outcomes(of uploads: [IntentID]) async throws -> [IntentOutcome] {
        let engine = IntentEngine(
            writer: bound.writer, readers: try bound.fixture.readers(), feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)
        let running = time.activity.root("test.engine") { () async -> Void in
            // The engine ends by its cancellation below; what it threw then is not this helper's outcome.
            _ = try? await engine.run()
        }
        var outcomes: [IntentOutcome] = []
        for upload in uploads {
            let outcome = await engine.handle(for: upload).outcome()
            outcomes.append(outcome == .removed ? .succeeded : outcome)
            guard case .succeeded = outcomes.last else {
                break
            }
        }
        running.cancel()
        _ = await running.value
        return outcomes
    }

    /// The recorded refusals.
    func refusals() async throws -> Int64 {
        try await CryptoStore.read(try bound.fixture.readers()) { txn throws(StoreFailure) in
            try txn.query(RecordedRefusals.all, NoBindings()).first ?? 0
        }
    }

    /// Where the verified pins stand.
    func standing() async throws -> HeldSigningStanding {
        let own = own
        return try await CryptoStore.read(try bound.fixture.readers()) { snapshot throws(StoreFailure) in
            try HeldVerifications.standing(of: own, in: snapshot)
        }
    }

    /// The `heldVerificationsSigned` row.
    func heldRow() async throws -> FabricAccount.BootstrapRow? {
        try await CryptoStore.read(try bound.fixture.readers()) { (snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FabricAccount.BootstrapRow? in
            try DeviceBootstrap.rows(in: snapshot).first { $0.item == .heldVerificationsSigned }
        }
    }

    /// The live `e2ee.uploadSignatures` intents.
    func uploadIntents() async throws -> Int64 {
        try await CryptoStore.read(try bound.fixture.readers()) { txn throws(StoreFailure) in
            try txn.query(LiveUploads.ofKind, UploadSignaturesKind.id.rawValue).first ?? 0
        }
    }

    /// Runs production's readiness loop until its first pass reported progress, then stops it.
    func runLoopOnce() async throws {
        let loop = CrossSigningReadinessLoop(
            writer: bound.writer, readers: try bound.fixture.readers(), feed: feed, own: own, kinds: kinds,
            context: { RuntimeUnit.context })
        let liveness = LivenessReporter(loop: CrossSigningReadinessLoop.name)
        let running = Task { try await loop.run(liveness: liveness) }
        await liveness.waitForProgress(beyond: 0)
        running.cancel()
        _ = await running.result
    }

    /// Runs `body` in one fenced write.
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.write(bound.writer, body).value
    }

    /// A cross-signing key object of `user` for `usage`, signed by each of `signatures`.
    static func object(user: UserId, usage: String, key: Ed25519PublicKey, signatures: [ObjectSigner]) throws -> CrossSigningKeyObject {
        let keyText = key.base64
        let unsigned: JSONValue = ["user_id": user.jsonValue(), "usage": [.string(usage)], "keys": [JSONKey("ed25519:\(keyText)"): .string(keyText)]]
        guard !signatures.isEmpty else {
            return try CrossSigningKeyObject(json: try JSONDocument.parse(unsigned.encoded()).root)
        }
        let covered = try CrossSigningKeyObject(json: try JSONDocument.parse(unsigned.encoded()).root).signedBytes()
        var bySigner = JSONObject()
        for signer in signatures {
            bySigner[JSONKey(signer.owner.rawValue)] = [JSONKey("ed25519:\(signer.key.publicKey.base64)"): .string(try signer.key.sign(covered).base64)]
        }
        let signed: JSONValue = [
            "user_id": user.jsonValue(), "usage": [.string(usage)], "keys": [JSONKey("ed25519:\(keyText)"): .string(keyText)], "signatures": .object(bySigner),
        ]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(signed.encoded()).root)
    }
}

/// One signature a test key object carries: whose key made it.
private struct ObjectSigner {
    /// The user the signature is filed under.
    let owner: UserId
    /// The signing key.
    let key: Ed25519PrivateKey
}

/// Another user's identity.
private struct PeerIdentity {
    /// The user.
    let user: UserId
    /// Their master key.
    let master: Ed25519PrivateKey
}

/// Counts the live intents of one kind.
private enum LiveUploads: StoreQuery {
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

/// Counts the recorded held-signature refusals.
private enum RecordedRefusals: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM held_signature_refusal" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The homeserver clock of the release's share checks, which never read the time.
private struct UnreadHomeserverClock: HomeserverClock {
    /// Unknown: nothing here dates anything.
    func now() -> Knowledge<ServerInstant> {
        .unknown(.notYetLoaded)
    }
}
