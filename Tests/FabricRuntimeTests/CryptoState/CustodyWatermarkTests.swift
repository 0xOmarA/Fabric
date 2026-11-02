import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The custody watermark inside the crypto-state repositories (EI 1.7, C13): every transaction that
/// advances outbound crypto state increments `identity_binding.watermark` exactly once, inbound writes never
/// do, and a rolled-back transaction leaves it where it was.
@Suite(.scratchDirectory)
struct CustodyWatermarkTests {
    /// Property over random sequences of transactions, each a random mix of outbound writes (key-ID
    /// reservation and key generation, Megolm session creation and encryption, Olm outbound session creation
    /// and encryption) and inbound writes (inbound Megolm and Olm sessions, Olm decryption successors,
    /// retirement marks, key publication, private keys, the gate), some rolled back: after each commit the
    /// watermark equals the number of committed transactions with at least one outbound write, every outbound
    /// write of a transaction returns that same value, and `watermark_commit` names the last transaction
    /// that advanced it. Weaker oracle (DC 20.2): the model is this test's own count; no counterpart can
    /// observe the watermark, which is Fabric's alone.
    @Test(arguments: [UInt64(0x5EED_0001), 0x5EED_0002, 0x5EED_0003])
    func everyOutboundCryptoWriteAdvancesWatermarkOncePerTransaction(seed: UInt64) async throws {
        // Arrange
        let bound = try await CryptoStore.bound()
        let world = try await CryptoWorld.seed(bound.writer)
        let baseline = try await CryptoWorld.binding(try bound.fixture.readers())
        var generator = SplitMix64(seed: seed)
        let plan = (0..<60).map { _ in PlannedTransaction.random(using: &generator, world: world) }

        // Act
        var observations: [TransactionObservation] = []
        for transaction in plan {
            let outcome = await StoreOutcome.of {
                try await CryptoStore.write(bound.writer) { txn throws(StoreFailure) in
                    try transaction.run(in: &txn, world: world)
                }
            }
            let after = try await CryptoWorld.binding(try bound.fixture.readers())
            observations.append(TransactionObservation(transaction: transaction, outcome: outcome, after: after))
        }

        // Assert
        var expected = baseline.watermark.value
        var lastAdvance = baseline.lastAdvance
        for (offset, observation) in observations.enumerated() {
            switch observation.outcome {
            case .returned(let committed) where observation.transaction.isOutbound:
                expected += 1
                lastAdvance = .commit(committed.record.commitSeq)
                #expect(committed.value.allSatisfy { $0.value == expected }, "transaction \(offset): \(committed.value)")
                #expect(committed.value.count == observation.transaction.outboundWrites, "transaction \(offset)")
            case .returned(let committed):
                #expect(committed.value.isEmpty, "transaction \(offset)")
            case .failed(let failure):
                #expect(failure == PlannedTransaction.rollbackFailure, "transaction \(offset)")
                #expect(observation.transaction.rollsBack, "transaction \(offset)")
            case .other(let description):
                Issue.record("transaction \(offset) threw \(description)")
            }
            #expect(observation.after.watermark.value == expected, "transaction \(offset)")
            #expect(observation.after.lastAdvance == lastAdvance, "transaction \(offset)")
        }
        #expect(observations.contains { $0.transaction.isOutbound && !$0.transaction.rollsBack })
        #expect(observations.contains { !$0.transaction.isOutbound && !$0.transaction.rollsBack })
        #expect(observations.contains { $0.transaction.isOutbound && $0.transaction.rollsBack })
        #expect(observations.contains { $0.transaction.outboundWrites > 1 && !$0.transaction.rollsBack })
    }

    /// A store without its identity binding cannot record outbound state: the write throws and the session it
    /// tried to store is not there afterwards.
    @Test func outboundWriteOnUnboundStoreRollsBackWithoutState() async throws {
        // Arrange
        let fixture = try await CryptoStore.fresh()
        let writer = try await fixture.writer()
        let material = try SessionMaterial.make()
        let id = material.session.sessionId

        // Act
        let outcome = await StoreOutcome.of {
            try await CryptoStore.write(writer) { txn throws(StoreFailure) in
                try OlmSessionStore.insertOutbound(material.session, peer: material.peer, in: &txn)
            }.value
        }
        let lookup = try await CryptoStore.read(try fixture.readers()) { snapshot throws(StoreFailure) in
            try OlmSessionStore.session(id, in: snapshot)
        }

        // Assert
        #expect(
            outcome
                == .failed(
                    .constraint(
                        ConstraintName(
                            kind: .storeInvariant,
                            detail: "identity_binding has no row; outbound crypto state cannot be recorded"))))
        guard case .confirmedAbsent = lookup else {
            Issue.record("the session survived the rolled-back write")
            return
        }
    }
}

/// The crypto state the random transactions act on: rooms with outbound sessions, and Olm sessions of both
/// origins, created before the sequence starts.
struct CryptoWorld: Sendable {
    /// Interned rooms.
    let rooms: [RoomNid]
    /// Sessions created here, to encrypt with.
    let outboundSessions: [OlmSessionId]
    /// Sessions created from peers' pre-key messages, to store decryption successors of.
    let inboundSessions: [OlmSessionId]
    /// A user to attribute inbound Megolm sessions to.
    let sender: UserNid

    /// Interns three rooms and a user, and stores the Olm account, an outbound Megolm session per room and
    /// four Olm sessions.
    static func seed(_ writer: FencedWriter) async throws -> CryptoWorld {
        let outbound = try (0..<2).map { _ in try SessionMaterial.make() }
        let inbound = try (0..<2).map { _ in try SessionMaterial.make() }
        let secrets = try OlmAccountSecrets.generate()
        let roomIDs = try ["!one:example.org", "!two:example.org", "!three:example.org"].map { try RoomId($0) }
        let user = try UserId("@peer:example.org")
        return try await CryptoStore.write(writer) { txn throws(StoreFailure) in
            let rooms = try roomIDs.map { room throws(StoreFailure) in try txn.intern(room) }
            let sender = try txn.intern(user)
            try OlmAccountStore.create(NewOlmAccount(secrets: secrets, deviceKeys: Array("{}".utf8)), in: &txn)
            for room in rooms {
                _ = try OutboundMegolm.create(room: room, in: &txn)
            }
            for material in outbound {
                _ = try OlmSessionStore.insertOutbound(material.session, peer: material.peer, in: &txn)
            }
            for material in inbound {
                try OlmSessionStore.insertInbound(material.session, peer: material.peer, in: &txn)
            }
            return CryptoWorld(
                rooms: rooms, outboundSessions: outbound.map(\.session.sessionId),
                inboundSessions: inbound.map(\.session.sessionId), sender: sender)
        }.value
    }

    /// The binding's crypto columns as a reader sees them.
    static func binding(_ readers: ReaderPool) async throws -> CryptoBinding {
        let read = try await CryptoStore.read(readers) { snapshot throws(StoreFailure) in
            try IdentityBindingStore.binding(in: snapshot)
        }
        guard case .bound(let binding) = read else {
            throw WorldError.unbound
        }
        return binding
    }
}

/// Why the world could not be read.
enum WorldError: Error {
    /// The binding row is missing.
    case unbound
}

/// One write of a random transaction, with the indices of the room or session it acts on.
struct PlannedWrite: Sendable, CustomStringConvertible {
    /// What the write does.
    let kind: CryptoWriteKind
    /// Index into `CryptoWorld.rooms`.
    let room: Int
    /// Index into the session lists.
    let session: Int

    /// The kind, for failure messages.
    var description: String { "\(kind)" }

    /// Runs the write; returns the watermarks outbound repository calls returned.
    func run(in txn: inout WriteTransaction, world: CryptoWorld) throws(StoreFailure) -> [CustodyWatermark] {
        let room = world.rooms[self.room % world.rooms.count]
        switch kind {
        case .generateKeys:
            let reservation = try OlmAccountStore.reserveKeyIds(try lifted { () throws(PreKeyIdError) in try KeyIdCount(2) }, in: &txn)
            let keys = try reservation.ids.map { id throws(StoreFailure) in
                NewPreKey(
                    id: id, kind: .oneTime, privateKey: try lifted { () throws(KeyValidationError) in try Curve25519PrivateKey.generate() },
                    signedJSON: Array("{}".utf8))
            }
            return [reservation.watermark, try PreKeyStore.insert(keys, batch: IntentID.random(), in: &txn)]
        case .createOutboundMegolm:
            try OutboundMegolmStore.discard(room: room, in: &txn)
            return [try OutboundMegolm.create(room: room, in: &txn)]
        case .encryptMegolm:
            guard case .found(let stored) = try OutboundMegolmStore.session(for: room, in: txn), stored.retirement == .active
            else {
                try OutboundMegolmStore.discard(room: room, in: &txn)
                return [try OutboundMegolm.create(room: room, in: &txn)]
            }
            let encryption = try lifted { () throws(MegolmError) in try Megolm.encrypt(stored.state, Array("hi".utf8)) }
            return [try OutboundMegolmStore.storeEncrypted(encryption.successor, room: room, in: &txn)]
        case .createOutboundOlm:
            let material = try lifted { () throws(any Error) in try SessionMaterial.make() }
            return [try OlmSessionStore.insertOutbound(material.session, peer: material.peer, in: &txn)]
        case .encryptOlm:
            let id = world.outboundSessions[session % world.outboundSessions.count]
            guard case .found(let stored) = try OlmSessionStore.session(id, in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "seeded session missing"))
            }
            let encryption = try lifted { () throws(OlmError) in try Olm.encrypt(stored.state, Array("hi".utf8)) }
            return [try OlmSessionStore.storeEncrypted(encryption.successor, in: &txn)]
        case .insertInboundMegolm:
            let outbound = try lifted { () throws(MegolmError) in try Megolm.newOutbound() }
            let curve = try lifted { () throws(KeyValidationError) in try Curve25519PrivateKey.generate() }
            let claimed = try lifted { () throws(KeyValidationError) in try Ed25519PrivateKey.generate() }
            _ = try InboundMegolmStore.insert(
                NewInboundSession(
                    state: Megolm.inbound(fromOutbound: outbound), room: room,
                    sender: InboundSender(curve: curve.publicKey, user: world.sender, claimedEd25519: claimed.publicKey),
                    provenance: StoredProvenance(kind: .direct, payload: ProvenancePayload(bytes: [1])), sharedHistory: .notShared),
                in: &txn)
            return []
        case .storeDecryptedOlm:
            let id = world.inboundSessions[session % world.inboundSessions.count]
            guard case .found(let stored) = try OlmSessionStore.session(id, in: txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "seeded session missing"))
            }
            try OlmSessionStore.storeDecrypted(stored.state, in: &txn)
            return []
        case .insertInboundOlm:
            let material = try lifted { () throws(any Error) in try SessionMaterial.make() }
            try OlmSessionStore.insertInbound(material.session, peer: material.peer, in: &txn)
            return []
        case .markRetiring:
            try OutboundMegolmStore.markRetiring(room: room, in: &txn)
            return []
        case .publishKeys:
            for record in try PreKeyStore.keys(.oneTime, state: .generated, in: txn) {
                guard case .generated(let batch) = record.phase else {
                    continue
                }
                try PreKeyStore.markUploading(batch: batch, in: &txn)
                try PreKeyStore.markPublished(batch: batch, now: ServerInstant(milliseconds: 1_700_000_000_000), in: &txn)
            }
            return []
        case .storePrivateKey:
            let material = try lifted { () throws(PrivateKeyMaterialError) in
                try PrivateKeyMaterial(SecretBytes((0..<32).map { _ in UInt8.random(in: 0...255) }))
            }
            try PrivateKeyStore.store(material, as: .selfSigning, publicKey: [2], source: .generatedHere, in: &txn)
            return []
        case .confirmGate:
            try IdentityBindingStore.confirmGate(in: &txn)
            return []
        }
    }
}

/// The writes the property draws from.
enum CryptoWriteKind: Sendable, CaseIterable {
    /// Key-ID reservation and one-time key generation (two outbound repository calls).
    case generateKeys
    /// A new outbound Megolm session for a room.
    case createOutboundMegolm
    /// One Megolm encryption (or a replacement session when the room's is retiring).
    case encryptMegolm
    /// A new outbound Olm session.
    case createOutboundOlm
    /// One Olm encryption.
    case encryptOlm
    /// A new inbound Megolm session.
    case insertInboundMegolm
    /// An Olm decryption successor.
    case storeDecryptedOlm
    /// A new inbound Olm session.
    case insertInboundOlm
    /// A rotation trigger.
    case markRetiring
    /// Publication of generated keys.
    case publishKeys
    /// A private key.
    case storePrivateKey
    /// The identity gate confirmed.
    case confirmGate

    /// How many outbound repository calls the write makes.
    var outboundCalls: Int {
        switch self {
        case .generateKeys: 2
        case .createOutboundMegolm, .encryptMegolm, .createOutboundOlm, .encryptOlm: 1
        case .insertInboundMegolm, .storeDecryptedOlm, .insertInboundOlm, .markRetiring, .publishKeys,
            .storePrivateKey, .confirmGate:
            0
        }
    }
}

/// One random transaction: one to four writes, rolled back at the end in about one case in six.
struct PlannedTransaction: Sendable {
    /// The writes, in order.
    let writes: [PlannedWrite]
    /// Whether the body throws after its writes.
    let rollsBack: Bool

    /// The failure a rolled-back transaction throws.
    static let rollbackFailure = StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "planned rollback"))

    /// Whether any write is outbound.
    var isOutbound: Bool { outboundWrites > 0 }

    /// How many outbound repository calls the transaction makes.
    var outboundWrites: Int { writes.map(\.kind.outboundCalls).reduce(0, +) }

    /// A random transaction.
    static func random(using generator: inout SplitMix64, world: CryptoWorld) -> PlannedTransaction {
        let count = Int.random(in: 1...4, using: &generator)
        let writes = (0..<count).map { _ in
            PlannedWrite(
                kind: CryptoWriteKind.allCases.randomElement(using: &generator) ?? .confirmGate,
                room: Int.random(in: 0..<world.rooms.count, using: &generator),
                session: Int.random(in: 0..<8, using: &generator))
        }
        return PlannedTransaction(writes: writes, rollsBack: Int.random(in: 0..<6, using: &generator) == 0)
    }

    /// Runs every write, then throws when the transaction rolls back.
    func run(in txn: inout WriteTransaction, world: CryptoWorld) throws(StoreFailure) -> [CustodyWatermark] {
        var watermarks: [CustodyWatermark] = []
        for write in writes {
            watermarks += try write.run(in: &txn, world: world)
        }
        if rollsBack {
            throw Self.rollbackFailure
        }
        return watermarks
    }
}

/// What one transaction of the sequence ended with.
struct TransactionObservation: Sendable {
    /// The plan.
    let transaction: PlannedTransaction
    /// The commit and the watermarks returned, or the failure.
    let outcome: StoreOutcome<Committed<[CustodyWatermark]>>
    /// The binding read after it.
    let after: CryptoBinding
}

/// Outbound Megolm session creation with fixed rotation settings.
enum OutboundMegolm {
    /// Creates a fresh session for `room`; returns the watermark the creation returned.
    static func create(room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) -> CustodyWatermark {
        let state = try lifted { () throws(MegolmError) in try Megolm.newOutbound() }
        let key = try lifted { () throws(MegolmError) in try Megolm.sessionKey(state) }
        let rotation = try lifted { () throws(RotationSettingsError) in
            try RotationSettings(periodMilliseconds: 604_800_000, messageLimit: 100)
        }
        return try OutboundMegolmStore.create(
            NewOutboundSession(
                room: room, state: state, initialKey: key, createdAt: ServerInstant(milliseconds: 1_700_000_000_000),
                rotation: rotation, sharedHistory: .notShared),
            in: &txn)
    }
}

/// A small seeded generator (SplitMix64), so every failing sequence reproduces from its seed.
struct SplitMix64: RandomNumberGenerator, Sendable {
    /// The state.
    private var state: UInt64

    /// A generator at `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next value.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
