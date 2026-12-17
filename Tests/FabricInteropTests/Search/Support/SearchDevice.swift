import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestTime
import FabricWork
import Foundation

/// One Fabric device whose account store has DC's modules, `account` and `e2ee`, with the projections search
/// needs registered: `RelationsIndex` (effective content and its version, from EI's decrypted payloads) and
/// `SearchIndex` over EI's `DecryptedPayloadReader`. Room events are stored the way DC's batch stores them, and
/// in the same transaction the decryption service's step 5 runs over the encrypted ones, so a late key arriving
/// through `deliver` decrypts waiting events and marks `decryption`, exactly as in production.
struct SearchDevice: Sendable {
    /// The account's user.
    static let alice = (try? UserId("@alice:fabric.test")) ?? SearchDevice.unreachableUser
    /// The homeserver clock reading of these tests.
    static let receiveLimit = ServerInstant(milliseconds: 1_760_000_000_000)

    let own: OwnDevice
    /// The writer.
    let writer: FencedWriter
    let readers: ReaderPool
    /// DC's stored encrypted events, as the decryption service reads them back.
    let events: StoredEvents
    /// The ingest with the decryption service.
    let ingest: CryptoIngest
    /// The clocks that stamp the device's commits and run its job drain; nothing advances them.
    let time: ManualTimeSource

    /// A device over a fresh store.
    static func create() async throws -> SearchDevice {
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let own = OwnDevice(user: alice, device: try DeviceId("ALICEDEVICE"), account: account)
        let location = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "search-e2ee")), account: account)
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self])
        _ = try AccountStoreFile.create(location, modules: modules, creator: .app)
        let keys = CoreSealingKey()
        let registry = try ProjectionRegistry([
            RelationsIndex(ownUser: alice, plaintext: DecryptedRelationPlaintext()),
            SearchIndex(ownUser: alice, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(receiveLimit)),
        ])
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(location, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: location, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed())
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        let events = StoredEvents()
        let creator = IntentCreator(kinds: IntentKindRegistry())
        let ingest = CryptoIngest(
            device: own, creator: creator,
            sources: DecryptionSources(events: events, membership: VisibleMembership(), relevance: CandidateRelevance(), backup: NoKeyBackup()))
        let device = SearchDevice(own: own, writer: writer, readers: readers, events: events, ingest: ingest, time: ManualTimeSource())
        try await device.write { txn throws(StoreFailure) in try txn.execute(coreBinding, NoBindings(), effect: .bookkeeping) }
        return device
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = time.timeSource.continuousNow
        return try await writer.write(
            .commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body
        ).value
    }

    /// Stores `items` in `room` in one transaction, as a batch's timeline does, and runs step 5 of the decryption
    /// service over the encrypted ones in the same transaction.
    func store(_ items: [RoomItem], in room: RoomId) async throws -> RoomDecryptionSummary {
        let ingest = self.ingest
        let events = self.events
        return try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(joinedRoom, Parameters(roomNid, OwnMembership.joined.rawValue), effect: .bookkeeping)
            var encrypted: [EncryptedEventRef] = []
            for item in items {
                let reference = try txn.intern(item.id, receivedIn: roomNid)
                let sender = try txn.intern(item.sender)
                let raw = item.raw
                try txn.execute(
                    searchEventInsert,
                    Parameters(reference.nid, roomNid, sender, item.type, item.timestamp, item.malformed ? 3 : 1, raw, Int64(raw.count)),
                    effect: .changes([.timeline: [.room(room), .event(room, item.id)]]))
                if case .encrypted(let content) = item.body {
                    encrypted.append(
                        EncryptedEventRef(
                            nid: reference.nid, id: item.id, sender: item.sender,
                            originServerTimestamp: ServerInstant(milliseconds: item.timestamp), content: content))
                }
            }
            events.add(encrypted.map { StoredEncryptedEvent(room: room, event: $0) })
            return try ingest.decryptRoomEvents(encrypted, room: room, prepared: .none, in: &txn)
        }
    }

    /// Delivers `group`'s session from index 0 for `room`, as a backup restore does, in one transaction.
    func deliver(_ group: VodozemacGroup, room: RoomId, creator: UserId) async throws -> DeliverySummary {
        let copy = try await group.inboundCopy(at: 0)
        let decryption = ingest.decryption
        let claimed = try Ed25519PrivateKey.generate().publicKey
        let curve = try Curve25519PrivateKey.generate().publicKey
        return try await write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: curve, user: try txn.intern(creator), claimedEd25519: claimed)
            return try decryption.deliver(
                [
                    InboundCopy(
                        state: copy, room: try txn.intern(room), sender: sender, provenance: .backup(try BackupVersion.fixture()),
                        sharedHistory: .notShared)
                ], in: &txn)
        }
    }

    /// Every hit of `text`, page after page.
    func search(_ text: String, scope: SearchScope = .account) async throws -> [MessagePageHit] {
        let session = SearchSession(readers: readers, plaintext: DecryptedPayloadSearchSource())
        let query = SearchQuery(text: UserText(text), scope: scope, sequence: 1)
        guard case .page(var page) = try await session.firstPage(query) else {
            return []
        }
        var hits = page.hits
        while case .more(let cursor) = page.continuation {
            guard case .page(let next) = try await session.nextPage(query, after: cursor) else {
                break
            }
            page = next
            hits += next.hits
        }
        return hits
    }

    func coverage(of room: RoomId) async throws -> SearchCoverage? {
        let session = SearchSession(readers: readers, plaintext: DecryptedPayloadSearchSource())
        guard case .page(let page) = try await session.firstPage(
            SearchQuery(text: UserText("no-such-term-anywhere"), scope: .rooms(SearchRooms(single: room)), sequence: 1))
        else {
            return nil
        }
        return page.coverage[room]
    }

    /// Drains the search jobs until a pass commits nothing.
    func drain() async throws {
        var jobs = DeferredJobRegistry()
        try jobs.register(SearchIndexJob(plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(Self.receiveLimit)))
        let drain = JobDrain(writer: writer, readers: readers, jobs: jobs, role: .app, time: time.timeSource)
        while try await !drain.drainAvailable().chunks.isEmpty {}
    }

    func audit(_ rooms: [RoomId]) async throws -> ProjectionAuditReport {
        let registry = try ProjectionRegistry([
            RelationsIndex(ownUser: Self.alice, plaintext: DecryptedRelationPlaintext()),
            SearchIndex(ownUser: Self.alice, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(Self.receiveLimit)),
        ])
        return try await ProjectionAudit(registry: registry, readers: readers).audit(rooms.map(DirtyScope.room))
    }

    /// A user ID literal that cannot fail to parse; reaching it is a broken test.
    private static var unreachableUser: UserId {
        preconditionFailure("the test user ID literal is valid")
    }
}

/// One room event a test stores.
struct RoomItem: Sendable {
    let id: EventId
    let sender: UserId
    /// `origin_server_ts`.
    let timestamp: Int64
    /// What it carries.
    let body: RoomItemBody
    /// Whether it failed its grammar when received.
    let malformed: Bool

    /// The outer type.
    var type: String {
        switch body {
        case .text: "m.room.message"
        case .encrypted: "m.room.encrypted"
        }
    }

    /// The stored bytes.
    var raw: [UInt8] {
        let content: JSONValue =
            switch body {
            case .text(let text): malformed ? ["msgtype": "m.text"] : ["msgtype": "m.text", "body": .string(text)]
            case .encrypted(let content): content.jsonValue()
            }
        return JSONValue.object(
            JSONObject(members: [
                .init(key: "event_id", value: .string(id.rawValue)), .init(key: "type", value: .string(type)),
                .init(key: "sender", value: .string(sender.rawValue)),
                .init(key: "origin_server_ts", value: .number(JSONNumber(timestamp))), .init(key: "content", value: content),
            ])
        ).encoded()
    }
}

/// The content of a stored room event.
enum RoomItemBody: Sendable {
    /// A cleartext text message.
    case text(String)
    /// A Megolm-encrypted event.
    case encrypted(EncryptedEventContent)
}

/// The relations index's view of EI's decrypted payloads (the adapter FabricRuntime will provide, W9.1): a
/// decrypted event reads as its payload, versioned by the commit that stored the result.
struct DecryptedRelationPlaintext: RelationPlaintextSource {
    /// The transaction overload.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext {
        Self.map(try DecryptedPayloadReader().read(event, in: txn))
    }

    /// The snapshot overload.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext {
        Self.map(try DecryptedPayloadReader().read(event, in: snapshot))
    }

    /// The relations view of one read.
    private static func map(_ read: DecryptedRead) -> RelationPlaintext {
        guard case .decrypted(let decrypted) = read, let contents = try? decrypted.payload.contents() else {
            return .notDecrypted
        }
        let version = (0..<8).reversed().map { UInt8(truncatingIfNeeded: decrypted.version.value >> (Int64($0) * 8)) }
        return .decrypted(DecryptedRelationContent(type: contents.type.rawValue, content: contents.content, version: version))
    }
}

/// Inserts one event the way DC's timeline writers store it.
/// event, room, sender, type, timestamp, decode, bytes, size.
private let searchEventInsert: some StoreStatement<
    Parameters<EventNid, RoomNid, UserNid, String, Int64, Int64, [UInt8], Int64>
> = SyncModule.statement(
    """
    INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                       raw, raw_size, first_arrival, first_commit, timeline_entry)
    VALUES (?, ?, ?, ?, NULL, ?, ?, 1, NULL, ?, ?, 1, 1, 2)
    ON CONFLICT (event_nid) DO NOTHING
    """
)

extension BackupVersion {
    /// A backup version for deliveries in tests.
    static func fixture() throws(StoreFailure) -> BackupVersion {
        do {
            return try BackupVersion("1")
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "backup version literal"))
        }
    }
}

private let joinedRoom: some StoreStatement<Parameters<RoomNid, Int64>> = SyncModule.statement(
    """
    INSERT INTO room_meta (room_nid, own_membership, membership_epoch, room_epoch, live_state, live_epoch, state_coverage,
      state_stale_reason, state_coverage_commit, member_coverage, member_coverage_commit, member_partial_reason, bootstrap,
      last_stream_commit, live_gap_seq)
    VALUES (?1, ?2, 1, 1, 1, NULL, 2, NULL, 1, 2, 1, NULL, 1, 1, 0)
    ON CONFLICT (room_nid) DO NOTHING
    """
)
