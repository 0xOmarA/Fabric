internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricSync
internal import FabricTestDoubles
internal import Foundation

/// A seeded account store with the counts registered and one staged event per room.
struct UnreadBenchStore: Sendable {
    /// The writer.
    let writer: FencedWriter
    /// The staged event of each room.
    let staged: [StagedEvent]
    /// Their integers, contiguous.
    let range: StagedRange

    /// Seeds a fresh store under `folder`.
    static func seed(in folder: URL) async throws(SyntheticSeedingError) -> UnreadBenchStore {
        let secrets = EphemeralSecretStore()
        do throws(EphemeralSecretStoreError) {
            try secrets.provisionSealingKey(.sealingKey, seed: 7)
        } catch {
            throw .secrets(error)
        }
        let modules: SchemaModuleSet
        do throws(SchemaModuleSetError) {
            modules = try AccountSchema.dataCoreModuleSet()
        } catch {
            throw .modules(error)
        }
        let ids: BenchUsers
        do throws(StoreFailure) {
            ids = try BenchUsers.make()
        } catch {
            throw .store(error)
        }
        let location = StoreLocation(root: FabricPaths(root: folder), account: ids.key)
        let writer: FencedWriter
        do {
            _ = try AccountStoreFile.create(location, modules: modules, creator: .app)
            let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber)
                .acquire(location, as: .app, wait: .immediate)
            let counts = UnreadCounts(account: ids.account, plaintext: NoDecryptedPayloads())
            writer = try FencedWriter(
                store: location, lease: lease, registry: try ProjectionRegistry([counts]),
                sealing: secrets.sealingKeyProvider(for: .sealingKey), feed: ChangeFeed())
        } catch let failure as StoreFailure {
            throw .store(failure)
        } catch let failure as OwnershipFailure {
            throw .ownership(failure)
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "bench registry")))
        }
        do throws(StoreFailure) {
            for index in 0..<UnreadApplyFortyRooms.roomCount {
                try await seedRoom(index, users: ids, through: writer)
            }
            let staged = try await stage(users: ids, through: writer)
            guard let first = staged.first?.nid, let last = staged.last?.nid,
                last.value - first.value + 1 == Int64(staged.count)
            else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "staged events are not contiguous"))
            }
            return UnreadBenchStore(writer: writer, staged: staged, range: StagedRange(first: first, last: last))
        } catch {
            throw .store(error)
        }
    }

    /// Joins room `index` and seeds its messages.
    private static func seedRoom(_ index: Int, users: BenchUsers, through writer: FencedWriter) async throws(StoreFailure) {
        let room = try BenchIDs.room(index)
        let delta = try BenchIDs.joinDelta(room)
        try await write(writer) { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: users.account).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
        }
        var since: Int?
        for start in stride(from: 0, to: UnreadApplyFortyRooms.seededPerRoom, by: UnreadApplyFortyRooms.chunk) {
            let end = min(start + UnreadApplyFortyRooms.chunk, UnreadApplyFortyRooms.seededPerRoom)
            let batch = try BenchIDs.batch(room: room, roomIndex: index, range: start..<end, since: since, sender: users.sender)
            try await write(writer) { txn throws(StoreFailure) in try place(batch, room: room, users: users, in: &txn) }
            since = end
        }
    }

    /// Places one more message in every room in one transaction, as one sync batch does; returns them in
    /// room order, which is the order their integers were interned in.
    private static func stage(users: BenchUsers, through writer: FencedWriter) async throws(StoreFailure) -> [StagedEvent] {
        let position = UnreadApplyFortyRooms.seededPerRoom
        let batches = try (0..<UnreadApplyFortyRooms.roomCount).map { (index: Int) throws(StoreFailure) -> BenchBatch in
            try BenchIDs.batch(room: try BenchIDs.room(index), roomIndex: index, range: position..<(position + 1), since: position, sender: users.sender)
        }
        return try await write(writer) { txn throws(StoreFailure) in
            var staged: [StagedEvent] = []
            for batch in batches {
                let room = batch.batch.room
                try txn.isolated(.room(room)) { txn throws(StoreFailure) in try place(batch, room: room, users: users, in: &txn) }
                guard let event = batch.batch.events.first?.id, case .interned(let reference) = try txn.lookup(event),
                    case .interned(let roomNid) = try txn.lookup(room)
                else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "staged event not stored"))
                }
                staged.append(StagedEvent(room: room, roomNid: roomNid, event: event, nid: reference.nid))
            }
            return staged
        }
    }

    /// Merges a batch at the live end and resolves its receipts.
    private static func place(_ batch: BenchBatch, room: RoomId, users: BenchUsers, in txn: inout WriteTransaction) throws(StoreFailure) {
        let evidence = ContinuityEvidence.ofSync(batch.edges, eventCount: batch.batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
        let outcome = try TimelineMerge.apply(batch.batch, at: .liveEnd, evidence: evidence, in: &txn)
        try ReceiptResolution.resolve(after: outcome, room: room, account: users.account, in: &txn)
    }

    /// One run: the batch's projection pass, rolled back.
    func replayBatch() async throws(StoreFailure) {
        let staged = staged
        let range = range
        let timeline = Set(staged.flatMap { [DirtyScope.room($0.room), .event($0.room, $0.event)] })
        let receipts = Set(staged.map { DirtyScope.room($0.room) })
        do {
            try await Self.write(writer) { txn throws(StoreFailure) in
                try txn.execute(BenchRestage.events, Parameters(range.first, range.last), effect: .changes([.timeline: timeline]))
                try txn.execute(BenchForeignReceipts.rooms, NoBindings(), effect: .changes([.othersReceipts: receipts]))
                for event in staged {
                    try txn.runProjections([.perEvent, .perRoom], restrictedTo: .room(event.room))
                }
                throw StoreFailure.constraint(BenchRollback.name)
            }
        } catch StoreFailure.constraint(BenchRollback.name) {
            return
        }
    }

    /// Runs `body` in one commit.
    private static func write<Value: Sendable>(
        _ writer: FencedWriter, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Value {
        let now = ContinuousClock.now
        return try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body).value
    }
}

/// The staged event of one room.
struct StagedEvent: Sendable {
    /// The room.
    let room: RoomId
    /// Its integer.
    let roomNid: RoomNid
    /// The event.
    let event: EventId
    /// Its integer.
    let nid: EventNid
}

/// The contiguous integers of the staged events.
struct StagedRange: Sendable {
    /// The first.
    let first: EventNid
    /// The last.
    let last: EventNid
}

/// The rollback of every run.
enum BenchRollback {
    /// The constraint a run throws to roll its transaction back.
    static let name = ConstraintName(kind: .storeInvariant, detail: "unread bench rollback")
}

/// Identifiers and batches of the scenario.
enum BenchIDs {
    /// Room `index`.
    static func room(_ index: Int) throws(StoreFailure) -> RoomId {
        try identifier { () throws(IdentifierError) in try RoomId("!bench\(index):bench.example") }
    }

    /// Message `position` of room `room`.
    static func event(room: Int, position: Int) throws(StoreFailure) -> EventId {
        try identifier { () throws(IdentifierError) in try EventId("$b\(room)-\(position)") }
    }

    /// The join of a two-member room, with a complete state snapshot.
    static func joinDelta(_ room: RoomId) throws(StoreFailure) -> RoomDelta {
        let events = [
            #"{"event_id":"$create-\#(room.rawValue)","type":"m.room.create","state_key":"","sender":"@sender:bench.example","origin_server_ts":1,"content":{"room_version":"11"}}"#,
            #"{"event_id":"$sender-\#(room.rawValue)","type":"m.room.member","state_key":"@sender:bench.example","sender":"@sender:bench.example","origin_server_ts":1,"content":{"membership":"join"}}"#,
            #"{"event_id":"$me-\#(room.rawValue)","type":"m.room.member","state_key":"@me:bench.example","sender":"@me:bench.example","origin_server_ts":1,"content":{"membership":"join"}}"#,
        ]
        let decoded = try events.map { (text: String) throws(StoreFailure) -> Decoded<TimelineEvent> in
            do {
                return TimelineEvent.decode(try JSONDocument.parse(Array(text.utf8)).root, room: .container(room))
            } catch {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "bench state"))
            }
        }
        let limit = try limit(20)
        return RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: decoded), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: limit), receipts: [],
            accountData: [], hints: .none)
    }

    /// The sync batch of messages `range` of a room.
    static func batch(room: RoomId, roomIndex: Int, range: Range<Int>, since: Int?, sender: UserId) throws(StoreFailure) -> BenchBatch {
        let events = try range.map { (position: Int) throws(StoreFailure) -> BatchEvent in
            let id = try event(room: roomIndex, position: position)
            let raw = #"{"event_id":"\#(id.rawValue)","type":"m.room.message","sender":"@sender:bench.example","origin_server_ts":1700000000000,"content":{"msgtype":"m.text","body":"message \#(position)"}}"#
            return BatchEvent(
                id: id, sender: sender, type: try identifier { () throws(IdentifierError) in try EventType("m.room.message") },
                category: .message, originTimestamp: ServerInstant(milliseconds: 1_700_000_000_000), decode: .valid, raw: Array(raw.utf8))
        }
        let edges = SyncTimelineEdges(
            limited: .notLimited, prevBatch: nil, requestedLimit: try limit(range.count + 1),
            since: try since.map { (value: Int) throws(StoreFailure) in try identifier { () throws(IdentifierError) in try SyncToken("t\(value)") } },
            epoch: 1)
        do {
            return BenchBatch(batch: try ServerOrderedBatch(room: room, events: events, arrival: .liveSync, edges: .sync(edges)), edges: edges)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "bench batch"))
        }
    }

    /// A timeline limit.
    private static func limit(_ value: Int) throws(StoreFailure) -> TimelineLimit {
        do {
            return try TimelineLimit(value)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "bench limit"))
        }
    }

    /// An identifier, its validation failure reported as a store invariant (the scenario's IDs are constants).
    static func identifier<Value>(_ make: () throws(IdentifierError) -> Value) throws(StoreFailure) -> Value {
        do {
            return try make()
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "bench identifier"))
        }
    }
}

/// A batch with its edges.
struct BenchBatch: Sendable {
    /// The batch.
    let batch: ServerOrderedBatch
    /// Its edges.
    let edges: SyncTimelineEdges
}

/// Marks the staged events as placed by the transaction being built, so the projection pass treats them as
/// the batch's new events.
enum BenchRestage: StoreStatement {
    /// By the contiguous range of their integers.
    case events

    /// The first and last integer.
    typealias Bindings = Parameters<EventNid, EventNid>

    /// The SQL; served by the partial index `timeline_item_event`.
    var sql: StaticString {
        """
        UPDATE timeline_item SET inserted_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        WHERE event_nid BETWEEN ?1 AND ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Stands for the batch's foreign receipts: a write that changes nothing and marks `othersReceipts`, which
/// no projection reads.
enum BenchForeignReceipts: StoreStatement {
    /// Every room.
    case rooms

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE receipt SET updated_commit = updated_commit WHERE 0" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The scenario's users and account key.
struct BenchUsers: Sendable {
    /// The account.
    let account: UserId
    /// The sender of every message.
    let sender: UserId
    /// The account's store key.
    let key: AccountKey

    /// The constant IDs.
    static func make() throws(StoreFailure) -> BenchUsers {
        BenchUsers(
            account: try BenchIDs.identifier { () throws(IdentifierError) in try UserId("@me:bench.example") },
            sender: try BenchIDs.identifier { () throws(IdentifierError) in try UserId("@sender:bench.example") },
            key: try BenchIDs.identifier { () throws(IdentifierError) in try AccountKey("00000000000000000000000000000040") })
    }
}
