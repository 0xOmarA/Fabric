import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratch
import FabricWork
import Foundation
import Synchronization

/// One owned account store with every module of the production composition, the projections the eviction must keep
/// consistent (relations, summaries, counts, the notification ledger, search) and EI's decryption service, written only
/// through production writers: room state through `RoomStateIngest`, events through `TimelineMerge` at the live end
/// (spaced page boundaries from each batch's `prev_batch`) and into gaps, decryption through `CryptoIngest`.
///
/// The compaction job under test is the one the runtime registers (`AccountCompaction`), over the real participants.
struct CompactionStore: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// Another member.
    static let alice = try! UserId("@alice:example.org")
    /// The account's key.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")

    /// The store's location.
    let store: StoreLocation
    /// The owner's writer.
    let writer: FencedWriter
    /// Reader connections.
    let readers: ReaderPool
    /// EI's ingest, whose decryption service the participants use.
    let crypto: CryptoIngest

    /// A new store under a scratch folder.
    static func make(named name: String = "compaction") async throws -> CompactionStore {
        let root = try TestScratch.newFolder(named: name)
        let store = StoreLocation(root: FabricPaths(root: root), account: account)
        let modules = try AccountComposition.accountModules()
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keys = FixtureSealingKey()
        let plaintext = DecryptedRelationPlaintext()
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item")
        let registry = try ProjectionRegistry([
            RelationsIndex(ownUser: me, plaintext: plaintext), RoomSummary(ownUser: me, plaintext: plaintext, previewWords: words),
            UnreadCounts(account: me, plaintext: plaintext),
            NotificationLedger(
                configuration: LedgerConfiguration(
                    account: me, accountKey: account, plaintext: plaintext, homeserverClock: UnknownHomeserverClock(), vocabulary: words)),
            SearchIndex(ownUser: me, plaintext: DecryptedPayloadSearchSource(), clock: FixedSearchReceiveClock(ServerInstant(milliseconds: 1_800_000_000_000))),
        ])
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed())
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        let own = OwnDevice(user: me, device: try DeviceId("COMPACT"), account: account)
        let crypto = CryptoIngest(
            device: own, creator: IntentCreator(kinds: IntentKindRegistry()),
            sources: DecryptionSources(events: StoredEncryptedEvents(), membership: VisibleMembership(), relevance: MutedRelevance(), backup: KeyBackupStatus()))
        return CompactionStore(store: store, writer: writer, readers: readers, crypto: crypto)
    }

    /// The compaction job the runtime registers, under `policy`, with the homeserver at `now`.
    func job(policy: CompactionPolicy, now: ServerInstant = ServerInstant(milliseconds: 1_800_000_000_000)) -> CompactionJob {
        AccountCompaction.job(
            account: Self.me, decryption: crypto.decryption, clock: StoppedHomeserverClock(instant: now),
            checkpointer: WALCheckpointer(store: store, profile: .host), policy: policy)
    }

    /// The policy of the tests: the user's 4 GB replaced by `budget`, every room evictable, `kept` newest events.
    static func policy(budget: Int64 = 1, kept: Int = 5_000) -> CompactionPolicy {
        CompactionPolicy.standard.lowered(keptNewestEvents: kept, evictableRooms: .every, budget: .fixed(try! StoreBytes(budget)))
    }

    /// Joins `room` with the account and Alice joined.
    func join(_ room: RoomId) async throws {
        let local = Self.local(of: room)
        var state = [
            try Self.event(#"{"event_id":"$\#(local)-create","type":"m.room.create","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"room_version":"11"}}"#, in: room)
        ]
        for (index, user) in [Self.me, Self.alice].enumerated() {
            state.append(
                try Self.event(
                    #"{"event_id":"$\#(local)-member\#(index)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000000000,"content":{"membership":"join"}}"#,
                    in: room))
        }
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let ingest = RoomStateIngest(account: Self.me)
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Places `count` messages from Alice at the live end in sync batches of `batch` events, each batch with the
    /// `prev_batch` `<prefix>-p<k>`; returns the event IDs oldest first.
    @discardableResult
    func history(_ count: Int, prefix: String, in room: RoomId, batch: Int = 100) async throws -> [EventId] {
        let messages = (0..<count).map { TestEvent.message("$\(prefix)\($0)", body: "\(prefix) word\($0)", at: 1_700_000_100_000 + Int64($0)) }
        try await syncBatches(messages, prefix: prefix, in: room, batch: batch)
        return try messages.map { try EventId($0.id) }
    }

    /// Places `events` at the live end in sync batches of `batch` events with `prev_batch` `<prefix>-p<k>`.
    func syncBatches(_ events: [TestEvent], prefix: String, in room: RoomId, batch: Int = 100) async throws {
        var start = 0
        var index = 0
        while start < events.count {
            let slice = Array(events[start..<min(start + batch, events.count)])
            let edges = SyncTimelineEdges(
                limited: .notLimited, prevBatch: try PaginationToken("\(prefix)-p\(index)"), requestedLimit: try TimelineLimit(10_000),
                since: try SyncToken("\(prefix)-s\(index)"), epoch: 1)
            let batchEvents = try slice.map { try $0.batchEvent(in: room) }
            let merged = try ServerOrderedBatch(room: room, events: batchEvents, arrival: .liveSync, edges: .sync(edges))
            let origin = CommitOrigin.syncBatch(
                TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
            _ = try await writer.write(origin, context: Self.context) { txn throws(StoreFailure) in
                try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: merged.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                    guard case .applied = try TimelineMerge.apply(merged, at: .liveEnd, evidence: evidence, in: &txn) else {
                        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a live-end merge found no site"))
                    }
                }
            }
            start += batch
            index += 1
        }
    }

    /// Applies a `/messages` page (newest first on the wire) into `gap` going back, with `end` when given.
    func page(_ events: [TestEvent], into gap: GapID, end: String?, in room: RoomId) async throws -> MergeReport {
        let oldestFirst = try events.map { try $0.batchEvent(in: room) }
        let batch = try ServerOrderedBatch(room: room, events: oldestFirst, arrival: .pagination, edges: .page)
        let evidence = ContinuityEvidence.paginationResponse(end: try end.map { try PaginationToken($0) }, bound: .unbounded)
        return try await writer.write(.pagination(TraceID.random(), .visibleGap(room)), context: Self.context) { txn throws(StoreFailure) in
            guard case .applied(let report) = try TimelineMerge.apply(batch, at: .gap(gap, .backward), evidence: evidence, in: &txn) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the page's gap is gone"))
            }
            return report
        }.value
    }

    /// Records the account's own `m.read` receipt at `event`, resolved at its key in the main sequence.
    func read(upTo event: EventId, in room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let user = try txn.intern(Self.me)
            guard case .interned(let reference) = try txn.lookup(event) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the read event is not stored"))
            }
            try txn.execute(TestReceiptWrite.ownRead, Parameters(roomNid, user, reference.nid), effect: .changes([.receipts: [.room(room)]]))
        }
    }

    /// Ends every notification gap fill, as a finished fill does (PN 1.7.7): the ledger opened one for the gap the
    /// first sync batch left before the history.
    func endGapWork() async throws {
        try await write { txn throws(StoreFailure) in try txn.execute(TestGapWorkDelete.all, NoBindings(), effect: .bookkeeping) }
    }

    /// Runs the job until it reports drained; returns the outcomes of the chunks it committed.
    @discardableResult
    func drain(_ job: CompactionJob) async throws -> [JobOutcome] {
        var outcomes: [JobOutcome] = []
        while true {
            let planning = try await readers.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }.value
            guard case .chunk(let plan) = planning else {
                return outcomes
            }
            let output = try await job.compute(plan)
            let outcome = try await writer.write(.job(CompactionJob.name, TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
                try job.commit(output, in: &txn)
            }.value
            outcomes.append(outcome)
            guard outcomes.count < 10_000 else {
                throw CompactionStoreError.neverDrained
            }
        }
    }

    /// The items of `room`'s main sequence, oldest first.
    func main(of room: RoomId) async throws -> [MainItem] {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(MainItemsProbe.ofRoom, room.rawValue) }.value
    }

    /// The gap row `gap`.
    func gap(_ gap: Int64) async throws -> GapProbeRow? {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(GapProbe.byID, gap).first }.value
    }

    /// A count of `probe` in a snapshot.
    func count(_ probe: CountProbe) async throws -> Int64 {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(probe, NoBindings()).first ?? 0 }.value
    }

    /// Whether `event` is interned.
    func isInterned(_ event: EventId) async throws -> Bool {
        try await readers.read { snapshot throws(StoreFailure) in
            if case .interned = try snapshot.lookup(event) {
                return true
            }
            return false
        }.value
    }

    /// The integer of `event`, when interned.
    func nid(of event: EventId) async throws -> EventNid? {
        try await readers.read { snapshot throws(StoreFailure) in
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return nil
            }
            return reference.nid
        }.value
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await writer.write(.commandImport(TraceID.random()), context: Self.context, body).value
    }

    /// Runs `body` on one snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Releases the writer.
    func release() async {
        await writer.release()
    }

    /// A commit context.
    static var context: CommitContext {
        let now = ContinuousClock.now
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// An event of `room` decoded from JSON text.
    static func event(_ json: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
    }

    /// The localpart of a room ID.
    static func local(of room: RoomId) -> String {
        String(room.rawValue.dropFirst().prefix { $0 != ":" })
    }
}

/// One event a test places.
struct TestEvent: Sendable {
    /// Its ID.
    let id: String
    /// Its sender.
    let sender: UserId
    /// Its type.
    let type: String
    /// Its content object as JSON text.
    let content: String
    /// Its server timestamp in milliseconds.
    let timestamp: Int64

    /// A text message from Alice.
    static func message(_ id: String, body: String, at timestamp: Int64) -> TestEvent {
        TestEvent(id: id, sender: CompactionStore.alice, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(body)"}"#, timestamp: timestamp)
    }

    /// A reaction from Alice to `target`.
    static func reaction(_ id: String, to target: String, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id: id, sender: CompactionStore.alice, type: "m.reaction",
            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(target)","key":"👍"}}"#, timestamp: timestamp)
    }

    /// The batch form DC merges.
    func batchEvent(in room: RoomId) throws -> BatchEvent {
        let json = #"{"event_id":"\#(id)","type":"\#(type)","sender":"\#(sender.rawValue)","origin_server_ts":\#(timestamp),"content":\#(content)}"#
        guard case .valid(let event, let raw) = try CompactionStore.event(json, in: room) else {
            throw CompactionStoreError.undecodable(id)
        }
        return BatchEvent(event, raw: raw.bytes)
    }
}

/// Why a fixture step failed.
enum CompactionStoreError: Error {
    /// A test event did not decode.
    case undecodable(String)
    /// The job kept reporting work.
    case neverDrained
}

/// A homeserver clock stopped at one instant.
struct StoppedHomeserverClock: FabricE2EE.HomeserverClock {
    /// The instant.
    let instant: ServerInstant

    /// The instant, known.
    func now() -> Knowledge<ServerInstant> {
        .known(instant)
    }
}

/// Every event was visible to the account when it was sent.
struct VisibleMembership: EventMembershipSource {
    /// Visible.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<MembershipAtEvent>
    {
        .known(.visible)
    }
}

/// No event would notify.
struct MutedRelevance: NotificationRelevance {
    /// Muted.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<EventRelevance>
    {
        .known(.muted)
    }
}

/// One item of a main sequence.
struct MainItem: Sendable, Equatable, SQLRowDecodable {
    /// `ItemKind` code.
    let kind: Int64
    /// The event's ID, for an event item.
    let event: String?
    /// The gap's ID, for a gap item.
    let gap: Int64?
    /// The item's key.
    let key: [UInt8]

    /// Decodes `kind, event_id, gap_id, order_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        kind = try row.int64(0)
        event = try row.optionalText(1)
        gap = try row.optionalInt64(2)
        key = try row.blob(3)
    }
}

/// Reads a room's main items.
enum MainItemsProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// One item.
    typealias Row = MainItem

    /// The SQL.
    var sql: StaticString {
        """
        SELECT i.kind, e.event_id, i.gap_id, i.order_key FROM timeline_item AS i
        JOIN timeline_sequence AS s ON s.sequence_id = i.sequence_id
        JOIN room_ref AS r ON r.room_nid = s.room_nid
        LEFT JOIN event_ref AS e ON e.event_nid = i.event_nid
        WHERE r.room_id = ?1 AND s.role = 1 ORDER BY i.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One gap row.
struct GapProbeRow: Sendable, Equatable, SQLRowDecodable {
    /// `backward_token`.
    let backward: String?
    /// `forward_token`.
    let forward: String?
    /// `cause` code.
    let cause: Int64

    /// Decodes `backward_token, forward_token, cause`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        backward = try row.optionalText(0)
        forward = try row.optionalText(1)
        cause = try row.int64(2)
    }
}

/// Reads a gap row.
enum GapProbe: StoreQuery {
    /// By ID.
    case byID

    /// The gap.
    typealias Bindings = Int64
    /// The row.
    typealias Row = GapProbeRow

    /// The SQL.
    var sql: StaticString { "SELECT backward_token, forward_token, cause FROM timeline_gap WHERE gap_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whole-store counts the assertions read.
enum CountProbe: StoreQuery {
    /// `event` rows.
    case events
    /// `event_ref` rows.
    case eventReferences
    /// Search rows: documents and pending rows (every counted message has exactly one).
    case searchRows
    /// Relation rows.
    case relations
    /// Page boundaries.
    case boundaries
    /// Decrypted payloads.
    case decrypted
    /// Replay-guard rows.
    case indexUses
    /// Inbound sessions.
    case inboundSessions
    /// Gap work rows.
    case gapWork
    /// Notification candidates.
    case candidates

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .events: "SELECT count(*) FROM event"
        case .eventReferences: "SELECT count(*) FROM event_ref"
        case .searchRows: "SELECT (SELECT count(*) FROM search_doc) + (SELECT count(*) FROM search_pending)"
        case .relations: "SELECT count(*) FROM event_relation"
        case .boundaries: "SELECT count(*) FROM timeline_page_boundary"
        case .decrypted: "SELECT count(*) FROM decrypted_event"
        case .indexUses: "SELECT count(*) FROM megolm_index_use"
        case .inboundSessions: "SELECT count(*) FROM inbound_megolm"
        case .gapWork: "SELECT count(*) FROM notify_gap_work"
        case .candidates: "SELECT count(*) FROM notify_candidate"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the account's own unthreaded `m.read` receipt at a placed event.
enum TestReceiptWrite: StoreStatement {
    /// The receipt.
    case ownRead

    /// Room, user, event.
    typealias Bindings = Parameters<RoomNid, UserNid, EventNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO receipt (room_nid, user_nid, receipt_type, raw_type, thread, thread_root_nid, event_nid, receipt_ts,
                                        resolved_key, updated_commit)
        SELECT ?1, ?2, 1, 'm.read', 1, -1, ?3, NULL, order_key, 0 FROM timeline_item WHERE event_nid = ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Deletes every notification gap work row.
enum TestGapWorkDelete: StoreStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_gap_work" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
