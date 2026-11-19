import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricWork
import Foundation
import Synchronization

/// The E2EE core's unit store (`CoreUnitStore`: a bound account store with the core's intent kinds) with an
/// Olm account, `RequestKeyKind` registered, `device_since` recorded and the decryption service reading test
/// sources: DC's stored events registered by the test, membership that admits every event, notify candidates
/// and no key backup. Sessions and events are made with Fabric's own Megolm: these tests check the service's
/// bookkeeping, and the interop suite checks the cryptography against vodozemac.
struct DecryptionUnit {
    /// The core store.
    let unit: CoreUnitStore
    /// Creates intents, `RequestKeyKind` included.
    let creator: IntentCreator
    /// DC's stored events.
    let events: UnitStoredEvents
    /// The ingest.
    let ingest: CryptoIngest
    /// The room of the tests.
    let room: RoomId
    /// What the ingest reads of DC and PN, kept so a relaunch reads the same.
    let sources: DecryptionSources

    /// The decryption service.
    var decryption: DecryptionService { ingest.decryption }

    /// A fresh store whose `device_since` is 1,000 ms, whose notification relevance is `relevance` (every event
    /// muted unless given). With `backup`, the decryption reads the key backup's state from the store (`KeyBackupStatus`)
    /// and may start the on-demand fetch (`BackupFetchKind`, whose network is unreachable: a test settles its answer);
    /// without, no backup is usable.
    static func make(relevance: any NotificationRelevance = UnitMutedRelevance(), backup: Bool = false) async throws -> DecryptionUnit {
        let unit = try await CoreUnitStore.make()
        var kinds = unit.kinds
        try kinds.register(RequestKeyKind(device: unit.own, sender: UnreachableServer(), custody: OpenCustody()))
        try kinds.register(CancelKeyRequestKind(device: unit.own, sender: UnreachableServer(), custody: OpenCustody()))
        let events = UnitStoredEvents()
        let sources = DecryptionSources(
            events: events, membership: UnitVisibleMembership(), relevance: relevance, backup: backup ? KeyBackupStatus() : NoKeyBackup())
        if backup {
            let decryption = CryptoIngest(device: unit.own, creator: IntentCreator(kinds: kinds), sources: sources).decryption
            try kinds.register(BackupFetchKind(device: unit.own, sender: UnreachableServer(), decryption: decryption, creator: IntentCreator(kinds: kinds)))
        }
        let creator = IntentCreator(kinds: kinds)
        let own = unit.own
        try await unit.write { txn throws(StoreFailure) in
            _ = try KeyMaintenance(creator: creator).createAccount(for: own, in: &txn)
            try txn.execute(UnitDeviceSince.set, Int64(1_000), effect: .bookkeeping)
        }
        return DecryptionUnit(
            unit: unit, creator: creator, events: events, ingest: CryptoIngest(device: unit.own, creator: creator, sources: sources),
            room: try RoomId("!room:fabric.test"), sources: sources)
    }

    /// The ingest a relaunch of the same store builds: a new decryption service, with a meter and a ratchet cache
    /// of its own, over the same sources.
    func relaunchedIngest() -> CryptoIngest {
        CryptoIngest(device: unit.own, creator: creator, sources: sources)
    }

    /// Runs `body` in one write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await unit.write(body)
    }

    /// Runs `body` on a fresh snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await unit.read(body)
    }

    /// Stores events encrypted by `session` with the given IDs, sender and bodies, in `container` (this room
    /// unless given), each payload naming `payloadRoom` (the container unless given).
    func events(
        _ ids: [String], from sender: UserId, session: inout MegolmOutboundState, room payloadRoom: RoomId? = nil,
        in container: RoomId? = nil
    ) async throws -> [EncryptedEventRef] {
        let room = container ?? self.room
        var built: [(EventId, EncryptedEventContent)] = []
        for id in ids {
            let payload: JSONValue = [
                "type": "m.room.message", "content": ["msgtype": "m.text", "body": .string(id)],
                "room_id": (payloadRoom ?? room).jsonValue(),
            ]
            let encryption = try Megolm.encrypt(session, payload.encoded())
            session = encryption.successor
            built.append(
                (
                    try EventId(id),
                    EncryptedEventContent(
                        payload: .megolm(
                            MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: try MegolmSessionIdText.of(session)))
                    )
                ))
        }
        let encrypted = built
        let refs = try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            return try encrypted.map { pair throws(StoreFailure) in
                EncryptedEventRef(
                    nid: try txn.intern(pair.0, receivedIn: roomNid).nid, id: pair.0, sender: sender,
                    originServerTimestamp: ServerInstant(milliseconds: 2_000), content: pair.1)
            }
        }
        events.add(refs.map { StoredEncryptedEvent(room: room, event: $0) })
        return refs
    }

    /// Runs step 5 for `refs` in one transaction.
    func decrypt(_ refs: [EncryptedEventRef]) async throws -> RoomDecryptionSummary {
        let ingest = self.ingest
        let room = self.room
        return try await write { txn throws(StoreFailure) in try ingest.decryptRoomEvents(refs, room: room, prepared: .none, in: &txn) }
    }

    /// Delivers Fabric's own inbound copy of `session` of `container` (this room unless given) with `provenance`,
    /// created by `creator`.
    func deliver(
        _ session: MegolmOutboundState, at index: UInt32 = 0, creator: UnitCreator, provenance: SessionProvenance,
        shared: SharedHistory = .notShared, in container: RoomId? = nil
    ) async throws -> DeliverySummary {
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(index)))
        let decryption = self.decryption
        let room = container ?? self.room
        return try await write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: creator.curve, user: try txn.intern(creator.user), claimedEd25519: creator.ed25519)
            return try decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: provenance, sharedHistory: shared)],
                in: &txn)
        }
    }

    /// The decryption state of `event`.
    func read(_ event: EncryptedEventRef) async throws -> DecryptedRead {
        try await read { snapshot throws(StoreFailure) in try DecryptedPayloadReader().read(event.nid, in: snapshot) }
    }

    /// The undecryptable reason of `event`, when it has one.
    func reason(of event: EncryptedEventRef) async throws -> UndecryptableReason? {
        guard case .undecryptable(let reason) = try await read(event) else {
            return nil
        }
        return reason
    }
}

/// A session's creating device: owner and keys.
struct UnitCreator: Sendable {
    /// The owner.
    let user: UserId
    /// The identity key.
    let curve: Curve25519PublicKey
    /// The signing key.
    let ed25519: Ed25519PublicKey

    /// A creator of `user` with fresh keys.
    static func of(_ user: UserId) throws -> UnitCreator {
        let secrets = try OlmAccountSecrets.generate()
        return UnitCreator(user: user, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
    }
}

/// The text ID of an outbound session.
enum MegolmSessionIdText {
    /// The FabricCore ID of `session`.
    static func of(_ session: MegolmOutboundState) throws -> FabricCore.MegolmSessionId {
        try FabricCore.MegolmSessionId(session.sessionId.value)
    }
}

/// DC's stored encrypted events for the unit tests.
final class UnitStoredEvents: EncryptedEventSource {
    /// The registered events.
    private let events = Mutex<[EventNid: StoredEncryptedEvent]>([:])

    /// An empty store.
    init() {}

    /// Registers `stored`.
    func add(_ stored: [StoredEncryptedEvent]) {
        events.withLock { table in stored.forEach { table[$0.event.nid] = $0 } }
    }

    /// Forgets `nid`'s message, as DC does once it no longer holds it.
    func remove(_ nid: EventNid) {
        _ = events.withLock { $0.removeValue(forKey: nid) }
    }

    /// The registered events among `nids`.
    func encryptedEvents(_ nids: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> [StoredEncryptedEvent] {
        events.withLock { table in nids.compactMap { table[$0] } }
    }
}

/// Membership that admits every event.
struct UnitVisibleMembership: EventMembershipSource {
    /// Visible.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<MembershipAtEvent>
    {
        .known(.visible)
    }
}

/// No event would notify.
struct UnitMutedRelevance: NotificationRelevance {
    /// Muted.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<EventRelevance>
    {
        .known(.muted)
    }
}

/// Sets `identity_binding.device_since`.
enum UnitDeviceSince: StoreStatement {
    /// The update.
    case set

    /// Milliseconds.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET device_since = ? WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { SchemaModuleID("account") }
}
