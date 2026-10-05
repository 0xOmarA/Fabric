internal import FabricCore
internal import FabricCrypto
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import Synchronization

/// One Megolm session of a scenario and the room events it encrypted, made with Fabric's own Megolm.
///
/// ```swift
/// let session = try BenchSession.encrypt(count: 200, label: "late0", in: room)
/// let refs = try await store.store([session], in: room)
/// let copy = try session.copy(in: room, provenance: .backup(version))
/// ```
struct BenchSession: Sendable {
    /// The session as created, at index 0, from which inbound copies are exported.
    let initial: MegolmOutboundState
    /// Its events, in index order.
    let events: [BenchEncryptedEvent]

    /// A new session that encrypted `count` text messages of `room`, with IDs `$<label>e<n>:bench.example`.
    static func encrypt(count: Int, label: String, in room: RoomId) throws(StoreFailure) -> BenchSession {
        let initial = try BenchInvariant.lifted("new megolm session") { () throws(MegolmError) in try Megolm.newOutbound() }
        let sessionId = try BenchInvariant.lifted("session id") { () throws(IdentifierError) in
            try FabricCore.MegolmSessionId(initial.sessionId.value)
        }
        var session = initial
        var events: [BenchEncryptedEvent] = []
        for index in 0..<count {
            let id = try BenchInvariant.lifted("event id") { () throws(IdentifierError) in try EventId("$\(label)e\(index):bench.example") }
            let payload: JSONValue = [
                "type": "m.room.message", "content": ["msgtype": "m.text", "body": .string("message \(index) of \(label)")],
                "room_id": room.jsonValue(),
            ]
            let current = session
            let encryption = try BenchInvariant.lifted("megolm encryption") { () throws(MegolmError) in
                try Megolm.encrypt(current, payload.encoded())
            }
            session = encryption.successor
            events.append(
                BenchEncryptedEvent(
                    id: id,
                    content: EncryptedEventContent(payload: .megolm(MegolmCiphertext(ciphertext: encryption.message.base64, sessionId: sessionId)))))
        }
        return BenchSession(initial: initial, events: events)
    }

    /// An inbound copy of the session from index 0 for `room`, arriving with `provenance`.
    func copy(in room: RoomId, provenance: SessionProvenance) throws(StoreFailure) -> BenchCopy {
        let initial = initial
        let state = try BenchInvariant.lifted("inbound copy") { () throws(MegolmError) in
            try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: initial), at: MessageIndex(0)))
        }
        return BenchCopy(state: state, room: room, provenance: provenance)
    }
}

/// One encrypted room event before DC stores it.
struct BenchEncryptedEvent: Sendable {
    /// The event ID.
    let id: EventId
    /// The `m.room.encrypted` content.
    let content: EncryptedEventContent
}

/// One inbound session copy ready to deliver: the sender's device and its integer are filled in inside the
/// delivering transaction.
struct BenchCopy: Sendable {
    /// The inbound state.
    let state: MegolmInboundState
    /// The room the session belongs to.
    let room: RoomId
    /// How the copy arrived.
    let provenance: SessionProvenance
}

/// A device of a scenario, with its owner and keys: the creator of every session, or the device that forwards
/// them.
struct BenchSender: Sendable {
    /// The owner.
    let user: UserId
    /// The device.
    let device: DeviceId
    /// The identity key.
    let curve: Curve25519PublicKey
    /// The signing key.
    let ed25519: Ed25519PublicKey

    /// Device `device` of `user` with fresh keys.
    static func generate(_ user: UserId, device: String) throws(StoreFailure) -> BenchSender {
        let secrets = try BenchInvariant.lifted("olm account secrets") { () throws(KeyValidationError) in try OlmAccountSecrets.generate() }
        return BenchSender(
            user: user, device: try BenchInvariant.lifted("device id") { () throws(IdentifierError) in try DeviceId(device) },
            curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
    }

    /// The device as listed evidence names it.
    var evidence: SenderEvidence {
        .device(device, curve25519: curve, ed25519: ed25519)
    }
}

/// DC's stored encrypted events, registered by the scenarios as they store them.
final class BenchStoredEvents: EncryptedEventSource {
    /// The registered events.
    private let events = Mutex<[EventNid: StoredEncryptedEvent]>([:])

    /// An empty store.
    init() {}

    /// Registers `stored`.
    func add(_ stored: [StoredEncryptedEvent]) {
        events.withLock { table in stored.forEach { table[$0.event.nid] = $0 } }
    }

    /// The registered events among `nids`.
    func encryptedEvents(_ nids: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> [StoredEncryptedEvent] {
        events.withLock { table in nids.compactMap { table[$0] } }
    }
}

/// PN's notification relevance: the events a scenario marks are notify candidates, every other event is muted.
final class BenchRelevance: NotificationRelevance {
    /// The candidates.
    private let candidates = Mutex<Set<EventNid>>([])

    /// No candidates.
    init() {}

    /// Makes `events` notify candidates.
    func mark(_ events: [EventNid]) {
        candidates.withLock { $0.formUnion(events) }
    }

    /// A candidate when marked, muted otherwise.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<EventRelevance>
    {
        .known(candidates.withLock { $0.contains(event.nid) } ? .candidate : .muted)
    }
}

/// Membership that admits every event: the account was joined when each was sent.
struct BenchVisibleMembership: EventMembershipSource {
    /// Visible.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<MembershipAtEvent>
    {
        .known(.visible)
    }
}

/// Custody that never waits; no outbound crypto runs in these benchmarks.
struct BenchCustody: OutboundCustody {
    /// Outbound crypto may run.
    func awaitOutboundAllowed() async {}

    /// Every watermark is mirrored.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}

/// A value a scenario's `prepare` builds and its runs read.
final class BenchSlot<Value: Sendable>: Sendable {
    /// The value, once prepared.
    private let value = Mutex<Value?>(nil)

    /// An empty slot.
    init() {}

    /// Sets the value.
    func set(_ new: Value) {
        value.withLock { $0 = new }
    }

    /// The value, when prepared.
    func get() -> Value? {
        value.withLock { $0 }
    }
}

/// The prepared inputs of a scenario whose runs each consume one, handed out in order.
final class BenchQueue<Input: Sendable>: Sendable {
    /// The inputs not yet handed out.
    private let remaining: Mutex<ArraySlice<Input>>

    /// A queue of `inputs`.
    init(_ inputs: [Input]) {
        remaining = Mutex(inputs[...])
    }

    /// The next input, or `nil` once every one was used.
    func next() -> Input? {
        remaining.withLock { $0.popFirst() }
    }
}

/// The scenarios' fixed inputs are valid by construction; a refusal of one is reported as a store invariant, the
/// only failure the bench framework's seeding cause carries besides its own.
enum BenchInvariant {
    /// Runs `body`, reporting its failure as a broken invariant named `what`.
    static func lifted<Value, Failure: Error>(_ what: String, _ body: () throws(Failure) -> Value) throws(StoreFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "\(what): \(error)"))
        }
    }
}
