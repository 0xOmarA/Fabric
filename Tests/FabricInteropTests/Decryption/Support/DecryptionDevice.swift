import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricWork
import Foundation

/// One Fabric device (W4.1's `CoreDevice`: a temporary account store with a published Olm account) with the
/// decryption service wired to test sources: DC's stored events, membership that admits every event, notify
/// candidates the test chooses and no key backup. `RequestKeyKind` is registered so undecryptable events can
/// open key requests.
struct DecryptionDevice: Sendable {
    /// The E2EE core device.
    let core: CoreDevice
    /// Creates intents, `RequestKeyKind` included.
    let creator: IntentCreator
    /// DC's stored encrypted events.
    let events: StoredEvents
    /// The notify candidates.
    let relevance: CandidateRelevance
    /// The ingest with the decryption service.
    let ingest: CryptoIngest

    /// The device's own user.
    var user: UserId { core.own.user }

    /// A device with `oneTimeKeys` published one-time keys; `device_since` is set to `deviceSince` milliseconds.
    static func create(oneTimeKeys: Int64 = 5, deviceSince: Int64 = 1_000) async throws -> DecryptionDevice {
        let core = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: oneTimeKeys)
        var kinds = core.kinds
        try kinds.register(RequestKeyKind(device: core.own, sender: ToDeviceServer(), custody: CoreCustody()))
        let creator = IntentCreator(kinds: kinds)
        let events = StoredEvents()
        let relevance = CandidateRelevance()
        let device = DecryptionDevice(
            core: core, creator: creator, events: events, relevance: relevance,
            ingest: Self.ingest(core: core, creator: creator, events: events, relevance: relevance))
        try await core.write { txn throws(StoreFailure) in
            try txn.execute(DeviceSinceStatement.set, deviceSince, effect: .bookkeeping)
        }
        return device
    }

    /// A fresh ingest over the same store, as a relaunch builds it (its decryption meter starts at zero).
    func relaunchedIngest() -> CryptoIngest {
        Self.ingest(core: core, creator: creator, events: events, relevance: relevance)
    }

    /// Interns `built` as events received in `room`, registers them with DC's stored events and returns their refs.
    func store(_ built: [MegolmRoomEvent], in room: RoomId) async throws -> [EncryptedEventRef] {
        let refs = try await core.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            return try built.map { event throws(StoreFailure) in
                EncryptedEventRef(
                    nid: try txn.intern(event.id, receivedIn: roomNid).nid, id: event.id, sender: event.sender,
                    originServerTimestamp: ServerInstant(milliseconds: 2_000), content: event.content)
            }
        }
        events.add(refs.map { StoredEncryptedEvent(room: room, event: $0) })
        return refs
    }

    /// Runs step 5 for `refs` of `room` in one transaction.
    func decrypt(
        _ refs: [EncryptedEventRef], in room: RoomId, prepared: PreparedDecryptions = .none, with ingest: CryptoIngest? = nil
    ) async throws -> RoomDecryptionSummary {
        let ingest = ingest ?? self.ingest
        return try await core.write { txn throws(StoreFailure) in
            try ingest.decryptRoomEvents(refs, room: room, prepared: prepared, in: &txn)
        }
    }

    /// Applies one to-device batch in one transaction.
    func applyToDevice(_ values: [JSONValue]) async throws -> ToDeviceSummary {
        let batch = try ToDeviceBatch.events(values)
        let context = IngestContext(
            continuity: .incremental(since: try SyncToken("s1")), nextBatch: try SyncToken("s2"), issuedAtCommit: try CommitSeq(0),
            serverTime: .known(ServerInstant(milliseconds: 1_760_000_000_000)), toDeviceCount: batch.count)
        let ingest = self.ingest
        return try await core.write { txn throws(StoreFailure) in try ingest.applyToDevice(batch, context: context, in: &txn) }
    }

    /// The decryption state of `event` in a fresh snapshot.
    func read(_ event: EncryptedEventRef) async throws -> DecryptedRead {
        try await core.read { snapshot throws(StoreFailure) in try DecryptedPayloadReader().read(event.nid, in: snapshot) }
    }

    /// The decrypted contents of `event`, or nil when it is not decrypted.
    func contents(of event: EncryptedEventRef) async throws -> DecryptedContents? {
        guard case .decrypted(let decrypted) = try await read(event) else {
            return nil
        }
        return try decrypted.payload.contents()
    }

    /// The ingest over `core` reading the given sources.
    private static func ingest(
        core: CoreDevice, creator: IntentCreator, events: StoredEvents, relevance: CandidateRelevance
    ) -> CryptoIngest {
        CryptoIngest(
            device: core.own, creator: creator,
            sources: DecryptionSources(events: events, membership: VisibleMembership(), relevance: relevance, backup: NoKeyBackup()))
    }
}

/// The content object of a payload, for comparison with decrypted contents.
extension JSONValue {
    /// The `content` member's compact bytes.
    var contentBytes: [UInt8] {
        guard case .object(let object) = self, let content = object["content"] else {
            return []
        }
        return content.encoded()
    }
}

/// Sets `identity_binding.device_since`.
private enum DeviceSinceStatement: StoreStatement {
    /// The update.
    case set

    /// Milliseconds.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE identity_binding SET device_since = ? WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}
