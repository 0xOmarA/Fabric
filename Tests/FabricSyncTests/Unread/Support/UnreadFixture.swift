import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import Foundation

/// An account store for `@me:example.org` with the relations index and the unread counts registered, and the
/// writes that feed them the way DC's batch pipeline does: the room joined from a complete state snapshot
/// (two members, so the push context is known), sync batches merged at the live end followed by receipt
/// resolution in the same transaction, gap fills, received receipts and decryption results.
///
/// Every helper commits one fenced transaction, so the projections run exactly as in production.
struct UnreadFixture {
    /// The account.
    static let me = try! UserId("@me:example.org")
    /// The room's other member.
    static let alice = try! UserId("@alice:example.org")
    /// Someone sending receipts who is not the account.
    static let bob = try! UserId("@bob:example.org")

    /// The store.
    let schema: SchemaFixture
    /// The writer with both projections registered.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The counts projection, for audits and rebuilds.
    let counts: UnreadCounts
    /// Decrypted payloads the plaintext source serves.
    let plaintexts: TestPlaintexts
    /// The change feed the writer publishes to.
    let feed: ChangeFeed

    /// A fresh store.
    static func make() async throws -> UnreadFixture {
        let schema = try await SchemaFixture.cloned()
        let plaintexts = TestPlaintexts()
        let counts = UnreadCounts(account: me, plaintext: plaintexts)
        let registry = try ProjectionRegistry([RelationsIndex(ownUser: me, plaintext: plaintexts), counts])
        let lease = try await FileLeaseAcquirer(modules: schema.modules, build: BuildIdentity.buildNumber)
            .acquire(schema.store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: schema.store, lease: lease, registry: registry, sealing: schema.keys, feed: feed)
        return UnreadFixture(schema: schema, writer: writer, readers: try schema.readers(), counts: counts, plaintexts: plaintexts, feed: feed)
    }

    /// Runs `body` in one commit.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await SchemaFixture.write(writer, body)
    }

    /// Runs `body` on a snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// Joins `room` with a complete snapshot of a two-member room (the account and Alice).
    func join(_ room: RoomId) async throws {
        let delta = try RoomEvents.join(RoomEvents.fullSnapshot(Self.baseState(of: room)), in: room)
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Merges a sync batch of `events` at the live end and resolves receipts, as the batch pipeline does.
    @discardableResult
    func sync(_ room: RoomId, _ events: [UnreadEvent], edges: SyncTimelineEdges) async throws -> MergeReport {
        let batch = try ServerOrderedBatch(room: room, events: events.map(\.batchEvent), arrival: .liveSync, edges: .sync(edges))
        return try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(
                    edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                try ReceiptResolution.resolve(after: outcome, room: room, account: Self.me, in: &txn)
                return try Self.report(outcome)
            }
        }
    }

    /// Merges a sync batch of `events` at the live end and settles it as the batch pipeline settles a room's delta
    /// (`SyncRoomSettlement`): receipts, bundled events and redactions after the merge, so a redaction and its target in
    /// one batch, and a target arriving after its redaction, commit redacted.
    @discardableResult
    func settledSync(_ room: RoomId, _ events: [UnreadEvent], edges: SyncTimelineEdges) async throws -> MergeReport {
        let received = try events.map { event in try ReceivedEvent(json: try JSONDocument.parse(event.roomJSON(room)).root) }
        let sorted = ReceivedRoomEvents(received, room: room, wireOrder: .oldestFirst, arrival: .liveSync)
        let batch = try sorted.batch(edges: .sync(edges))
        let settlement = FetchedEventSettlement(account: Self.me, payloads: NoStoredPayloads())
        return try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(
                    edges, eventCount: batch.events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                try settlement.afterMerge(outcome, of: sorted, members: [], in: &txn)
                return try Self.report(outcome)
            }
        }
    }

    /// Fills the room's oldest gap with one bounded backward page holding `events`.
    @discardableResult
    func fillGap(_ room: RoomId, with events: [UnreadEvent]) async throws -> MergeReport {
        let batch = try ServerOrderedBatch(room: room, events: events.map(\.batchEvent), arrival: .pagination, edges: .page)
        return try await write { txn throws(StoreFailure) in
            guard let gap = try txn.query(OldestGapProbe.ofRoom, room.rawValue).first?.gap else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no gap to fill"))
            }
            let outcome = try TimelineMerge.apply(
                batch, at: .gap(gap, .backward), evidence: .paginationResponse(end: nil, bound: .toBounded), in: &txn)
            try ReceiptResolution.resolve(after: outcome, room: room, account: Self.me, in: &txn)
            return try Self.report(outcome)
        }
    }

    /// Fills the room's oldest gap with one bounded backward page holding `events`, settled as the app's page
    /// exchange settles one: receipts, bundled events, member profiles and redactions after the merge. Without `end` the
    /// page reaches the gap's far side and closes it; with one, a gap stays below the page.
    @discardableResult
    func settledPage(_ room: RoomId, with events: [UnreadEvent], end: String? = nil) async throws -> MergeReport {
        let endToken = try end.map { try PaginationToken($0) }
        let received = try events.map { event in try ReceivedEvent(json: try JSONDocument.parse(event.roomJSON(room)).root) }
        let sorted = ReceivedRoomEvents(received, room: room, wireOrder: .oldestFirst, arrival: .pagination)
        let batch = try sorted.batch(edges: .page)
        let settlement = FetchedEventSettlement(account: Self.me, payloads: NoStoredPayloads())
        return try await write { txn throws(StoreFailure) in
            guard let gap = try txn.query(OldestGapProbe.ofRoom, room.rawValue).first?.gap else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no gap to fill"))
            }
            let outcome = try TimelineMerge.apply(
                batch, at: .gap(gap, .backward), evidence: .paginationResponse(end: endToken, bound: .toBounded), in: &txn)
            try settlement.afterMerge(outcome, of: sorted, members: [], in: &txn)
            return try Self.report(outcome)
        }
    }

    /// Stores a received receipt; returns the record of its commit.
    @discardableResult
    func receipt(_ room: RoomId, from user: UserId, at event: EventId, type: String = "m.read", thread: ReceiptThreadText = .unthreaded)
        async throws -> CommitRecord
    {
        let entries = try Self.receiptEntries(from: user, at: event, type: type, thread: thread)
        return try await writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            try ReceiptIngest(account: Self.me).apply(entries, room: room, in: &txn)
        }.record
    }

    /// Stores one sync batch's unthreaded `m.read` receipt of `user` and then its room account-data document, in
    /// one transaction and in the order the room ingest applies them (DC 6.4 step 5d, then 5e).
    func receiptThenRoomAccountData(_ room: RoomId, from user: UserId, at event: EventId, type: String, content: String) async throws {
        let entries = try Self.receiptEntries(from: user, at: event, type: "m.read", thread: .unthreaded)
        let document = try Self.roomAccountData(type: type, content: content)
        try await write { txn throws(StoreFailure) in
            try ReceiptIngest(account: Self.me).apply(entries, room: room, in: &txn)
            try RoomAccountDataIngest.apply([document], room: room, account: Self.me, in: &txn)
        }
    }

    /// The entries of an `m.receipt` content holding one receipt of `user` at `event`.
    private static func receiptEntries(from user: UserId, at event: EventId, type: String, thread: ReceiptThreadText) throws -> [ReceiptEntry] {
        let threadMember = thread.json.map { ",\"thread_id\":\"\($0)\"" } ?? ""
        let json = "{\"\(event.rawValue)\":{\"\(type)\":{\"\(user.rawValue)\":{\"ts\":1700000000000\(threadMember)}}}}"
        return ReceiptEntry.entries(of: try EventContentView(try JSONDocument.parse(Array(json.utf8)).root)).compactMap { decoded -> ReceiptEntry? in guard case .valid(let entry, _) = decoded else { return nil }; return entry }
    }

    /// A room account-data event of `type` with `content` (a JSON object), as a sync response carries it.
    static func roomAccountData(type: String, content: String) throws -> Decoded<AccountDataEvent> {
        Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
    }

    /// Records the decrypted payload of `event` and marks `decryption` at it, as EI does when a key arrives.
    func decrypt(_ event: EventId, in room: RoomId, type: String, content: String) async throws {
        plaintexts.set(event, DecryptedRelationContent(type: type, content: RawJSON(bytes: Array(content.utf8)), version: [1]))
        try await write { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event) else {
                return
            }
            try txn.execute(UnreadTouch.event, reference.nid, effect: .changes([.decryption: [.event(room, event)]]))
        }
    }

    /// The room's counts.
    func counts(_ room: RoomId) async throws -> RoomCountsReading {
        try await read { txn throws(StoreFailure) in try UnreadRead.counts(of: room, account: Self.me, in: txn) }
    }

    /// The room's main counts; a room without counts is a test setup failure.
    func mainCounts(_ room: RoomId) async throws -> ScopeCounts {
        guard case .counted(let counts) = try await counts(room) else {
            throw UnreadFixtureError.notCounted
        }
        return counts.main
    }

    /// Whether the room's main sequence still has a gap to fill.
    func hasGap(_ room: RoomId) async throws -> Bool {
        try await read { txn throws(StoreFailure) in try !txn.query(OldestGapProbe.ofRoom, room.rawValue).isEmpty }
    }

    /// Whether the stored rows equal what a rebuild computes (the projection audit, BB-A9).
    func auditMatches(_ room: RoomId) async throws -> Bool {
        let counts = counts
        return try await read { txn throws(StoreFailure) in
            try counts.digest(.room(room), from: txn) == counts.storedDigest(.room(room), in: txn)
        }
    }

    /// Everything one step of a property test compares, read in one transaction: the room's counts, the main-sequence
    /// keys of `events` that have one, the integers of the interned `threadRoots`, the effective read positions of
    /// main and of each interned thread root, and whether the stored rows equal a rebuild.
    func snapshot(_ room: RoomId, events: [EventId], threadRoots: [EventId]) async throws -> UnreadSnapshot {
        let counts = counts
        return try await read { txn throws(StoreFailure) in
            var keys: [EventId: OrderKey] = [:]
            for event in events {
                if let bytes = try txn.query(MainKeyProbe.ofEvent, event.rawValue).first {
                    keys[event] = try Self.orderKey(bytes)
                }
            }
            var roots: [EventId: EventNid] = [:]
            for root in threadRoots {
                if case .interned(let reference) = try txn.lookup(root) {
                    roots[root] = reference.nid
                }
            }
            var threadPositions: [EventId: ReadPositionResult] = [:]
            let mainPosition: ReadPositionResult
            if case .interned(let roomNid) = try txn.lookup(room) {
                mainPosition = try ReadPosition.effective(room: roomNid, scope: .main, account: Self.me, in: txn)
                for (root, nid) in roots {
                    threadPositions[root] = try ReadPosition.effective(room: roomNid, scope: .thread(root: nid), account: Self.me, in: txn)
                }
            } else {
                mainPosition = .beforeEverything
            }
            return UnreadSnapshot(
                counts: try UnreadRead.counts(of: room, account: Self.me, in: txn), keys: keys, rootNids: roots, mainPosition: mainPosition,
                threadPositions: threadPositions, audited: try counts.digest(.room(room), from: txn) == counts.storedDigest(.room(room), in: txn))
        }
    }

    /// An order key from stored bytes; malformed bytes are a corrupt row.
    private static func orderKey(_ bytes: [UInt8]) throws(StoreFailure) -> OrderKey {
        do {
            return try OrderKey(bytes: bytes)
        } catch {
            throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "malformed order key \(bytes)"))
        }
    }

    /// The effective read position of a scope.
    func position(_ room: RoomId, scope: TimelineScope) async throws -> ReadPositionResult {
        try await read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room) else {
                return .beforeEverything
            }
            return try ReadPosition.effective(room: nid, scope: scope, account: Self.me, in: txn)
        }
    }

    /// The integer of an interned event.
    func nid(_ event: EventId) async throws -> EventNid {
        try await read { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "event not interned"))
            }
            return reference.nid
        }
    }

    /// The stored receipt row of a user, by raw type and unthreaded.
    func receiptRow(_ room: RoomId, user: UserId, type: String = "m.read") async throws -> [StoredReceiptProbe] {
        try await read { txn throws(StoreFailure) in
            try txn.query(ReceiptProbe.unthreaded, Parameters(room.rawValue, user.rawValue, type))
        }
    }

    /// The main-sequence key of an event.
    func key(of event: EventId) async throws -> [UInt8]? {
        try await read { txn throws(StoreFailure) in try txn.query(MainKeyProbe.ofEvent, event.rawValue).first }
    }

    /// The main-sequence key of an event by ID text.
    func orderKey(of event: String) async throws -> OrderKey? {
        try await key(of: try EventId(event)).map { try OrderKey(bytes: $0) }
    }

    /// The state of a two-member room: create, power levels, history visibility, Alice and the account.
    static func baseState(of room: RoomId) throws -> [Decoded<TimelineEvent>] {
        try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-\(room.rawValue)", in: room),
            RoomEvents.state(
                "m.room.member", alice.rawValue, #"{"membership":"join","displayname":"Alice"}"#, id: "$alice-\(room.rawValue)", in: room),
            RoomEvents.state(
                "m.room.power_levels", "", #"{"users":{"@alice:example.org":100}}"#, id: "$power-\(room.rawValue)", in: room),
            RoomEvents.state(
                "m.room.history_visibility", "", #"{"history_visibility":"shared"}"#, id: "$visibility-\(room.rawValue)", in: room),
            RoomEvents.state(
                "m.room.member", me.rawValue, #"{"membership":"join","displayname":"Myself"}"#, id: "$me-\(room.rawValue)", in: room),
        ]
    }

    /// The report of an applied merge.
    private static func report(_ outcome: MergeOutcome) throws(StoreFailure) -> MergeReport {
        switch outcome {
        case .applied(let report): report
        case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
        }
    }
}

/// The thread of a receipt as the test writes it.
enum ReceiptThreadText: Sendable {
    /// No `thread_id`.
    case unthreaded
    /// `main`.
    case main
    /// A thread root.
    case thread(EventId)

    /// The `thread_id` text.
    var json: String? {
        switch self {
        case .unthreaded: nil
        case .main: "main"
        case .thread(let root): root.rawValue
        }
    }
}

/// One step's reads of `UnreadFixture.snapshot`, all from one snapshot.
struct UnreadSnapshot: Sendable {
    /// The room's counts.
    let counts: RoomCountsReading
    /// The main-sequence keys of the asked events that are placed in main.
    let keys: [EventId: OrderKey]
    /// The integers of the asked thread roots that are interned.
    let rootNids: [EventId: EventNid]
    /// The effective read position of main.
    let mainPosition: ReadPositionResult
    /// The effective read position of each interned thread root's thread.
    let threadPositions: [EventId: ReadPositionResult]
    /// Whether the stored count rows equal a rebuild (the projection audit, BB-A9).
    let audited: Bool
}

/// Why the fixture could not answer.
enum UnreadFixtureError: Error {
    /// The room has no counts.
    case notCounted
}

/// One event the tests deliver, with the bytes a server would send.
struct UnreadEvent: Sendable {
    /// The event ID.
    let id: EventId
    /// The sender.
    let sender: UserId
    /// The outer type.
    let type: String
    /// The state key of a state event.
    let stateKey: String?
    /// The content JSON text.
    let content: String
    /// The `unsigned` JSON text, when the event carries one.
    let unsigned: String?

    /// An event from its parts.
    init(id: EventId, sender: UserId, type: String, stateKey: String?, content: String, unsigned: String? = nil) {
        self.id = id
        self.sender = sender
        self.type = type
        self.stateKey = stateKey
        self.content = content
        self.unsigned = unsigned
    }

    /// A text message.
    static func message(_ id: String, from sender: UserId = UnreadFixture.alice, body: String = "hello there") -> UnreadEvent {
        UnreadEvent(id: try! EventId(id), sender: sender, type: "m.room.message", stateKey: nil, content: #"{"msgtype":"m.text","body":"\#(body)"}"#)
    }

    /// A message that mentions the account through `m.mentions`.
    static func mention(_ id: String, from sender: UserId = UnreadFixture.alice) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: sender, type: "m.room.message", stateKey: nil,
            content: #"{"msgtype":"m.text","body":"look here","m.mentions":{"user_ids":["@me:example.org"]}}"#)
    }

    /// A notice, which counts but is silent (`.m.rule.suppress_notices`).
    static func notice(_ id: String, from sender: UserId = UnreadFixture.alice) -> UnreadEvent {
        UnreadEvent(id: try! EventId(id), sender: sender, type: "m.room.message", stateKey: nil, content: #"{"msgtype":"m.notice","body":"bot says"}"#)
    }

    /// A reaction, which never counts.
    static func reaction(_ id: String, to target: EventId, from sender: UserId = UnreadFixture.alice) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: sender, type: "m.reaction", stateKey: nil,
            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(target.rawValue)","key":"+1"}}"#)
    }

    /// A topic change, a state event that never counts.
    static func topic(_ id: String, from sender: UserId = UnreadFixture.alice) -> UnreadEvent {
        UnreadEvent(id: try! EventId(id), sender: sender, type: "m.room.topic", stateKey: "", content: #"{"topic":"new"}"#)
    }

    /// A thread reply.
    static func threadReply(_ id: String, root: EventId, from sender: UserId = UnreadFixture.alice) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: sender, type: "m.room.message", stateKey: nil,
            content: #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)"}}"#)
    }

    /// An encrypted event (undecryptable until the test records its payload).
    static func encrypted(_ id: String, from sender: UserId = UnreadFixture.alice) -> UnreadEvent {
        UnreadEvent(
            id: try! EventId(id), sender: sender, type: "m.room.encrypted", stateKey: nil,
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AAAA","session_id":"s1","sender_key":"k","device_id":"D"}"#)
    }

    /// The event as a batch carries it.
    /// The event as a server sends it in `room`.
    func roomJSON(_ room: RoomId) -> [UInt8] {
        let stateMember = stateKey.map { ",\"state_key\":\"\($0)\"" } ?? ""
        let unsignedMember = unsigned.map { ",\"unsigned\":\($0)" } ?? ""
        let raw = "{\"event_id\":\"\(id.rawValue)\",\"room_id\":\"\(room.rawValue)\",\"type\":\"\(type)\",\"sender\":\"\(sender.rawValue)\"\(stateMember),\"origin_server_ts\":1700000000000,\"content\":\(content)\(unsignedMember)}"
        return Array(raw.utf8)
    }

    var batchEvent: BatchEvent {
        let stateMember = stateKey.map { ",\"state_key\":\"\($0)\"" } ?? ""
        let unsignedMember = unsigned.map { ",\"unsigned\":\($0)" } ?? ""
        let raw = "{\"event_id\":\"\(id.rawValue)\",\"type\":\"\(type)\",\"sender\":\"\(sender.rawValue)\"\(stateMember),\"origin_server_ts\":1700000000000,\"content\":\(content)\(unsignedMember)}"
        return BatchEvent(
            id: id, sender: sender, type: try! EventType(type), category: stateKey.map { .state(StateKey($0)) } ?? .message,
            originTimestamp: ServerInstant(milliseconds: 1_700_000_000_000), decode: .valid, raw: Array(raw.utf8))
    }
}

/// The oldest gap of a room's main sequence, by room ID.
enum OldestGapProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The gap.
    typealias Row = GapIDRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT g.gap_id FROM timeline_gap AS g JOIN timeline_sequence AS s ON s.sequence_id = g.sequence_id AND s.role = 1
        JOIN room_ref AS r ON r.room_nid = s.room_nid JOIN timeline_item AS ti ON ti.gap_id = g.gap_id
        WHERE r.room_id = ?1 ORDER BY ti.order_key LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// A gap ID column.
struct GapIDRow: Sendable, SQLRowDecodable {
    /// The gap.
    let gap: GapID

    /// Decodes column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        gap = try row.gapID(0)
    }
}

/// The main-sequence key of an event, by event ID.
enum MainKeyProbe: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// The key bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.order_key FROM timeline_item AS ti JOIN event_ref AS e ON e.event_nid = ti.event_nid
        JOIN timeline_sequence AS s ON s.sequence_id = ti.sequence_id AND s.role = 1 WHERE e.event_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// A user's unthreaded receipt row of a type, by IDs.
enum ReceiptProbe: StoreQuery {
    /// By room ID, user ID and raw type.
    case unthreaded

    /// Room ID, user ID, raw type.
    typealias Bindings = Parameters<String, String, String>
    /// The row.
    typealias Row = StoredReceiptProbe

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.event_id, r.resolved_key FROM receipt AS r JOIN room_ref AS rr ON rr.room_nid = r.room_nid
        JOIN user_ref AS u ON u.user_nid = r.user_nid JOIN event_ref AS e ON e.event_nid = r.event_nid
        WHERE rr.room_id = ?1 AND u.user_id = ?2 AND r.raw_type = ?3 AND r.thread = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// A receipt row as the tests read it.
struct StoredReceiptProbe: Sendable, Equatable, SQLRowDecodable {
    /// The event the latest receipt names.
    let event: String
    /// The resolved key bytes, when resolved.
    let resolved: [UInt8]?

    /// Decodes `event_id, resolved_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.text(0)
        resolved = try row.optionalBlob(1)
    }
}

/// Touches one event row so a mark can be recorded without changing data.
enum UnreadTouch: StoreStatement {
    /// The event.
    case event

    /// The event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString { "UPDATE event SET decode = decode WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}
