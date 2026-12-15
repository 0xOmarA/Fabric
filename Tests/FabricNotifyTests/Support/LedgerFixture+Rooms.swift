import FabricCore
import FabricJSON
import FabricNotify
import FabricProtocol
import FabricStore
import FabricSync
import Foundation

/// One event a test places, with the bytes a server would send.
struct TestEvent: Sendable {
    /// Its ID.
    let id: EventId
    /// Its sender.
    let sender: UserId
    /// Its envelope type.
    let type: String
    /// Its state key, for state events.
    let stateKey: String?
    /// Its content.
    let content: JSONValue
    /// `unsigned.age`, when sent.
    let age: Int64?
    /// Extra `unsigned` members.
    let unsigned: [JSONObject.Member]
    /// `origin_server_ts` in milliseconds.
    var originTimestamp: Int64 = 1_700_000_000_000

    /// A text message.
    static func text(_ id: String, from sender: UserId, _ body: String, age: Int64? = 1_000, mentions: [UserId] = [], thread: EventId? = nil) -> TestEvent {
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body)),
        ]
        if !mentions.isEmpty {
            members.append(JSONObject.Member(key: "m.mentions", value: ["user_ids": .array(mentions.map { .string($0.rawValue) })]))
        }
        if let thread {
            members.append(JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.thread", "event_id": .string(thread.rawValue)]))
        }
        return TestEvent(id: try! EventId(id), sender: sender, type: "m.room.message", stateKey: nil, content: .object(JSONObject(members: members)), age: age, unsigned: [])
    }

    /// An event of any type.
    static func event(_ id: String, from sender: UserId, type: String, content: JSONValue, age: Int64? = 1_000) -> TestEvent {
        TestEvent(id: try! EventId(id), sender: sender, type: type, stateKey: nil, content: content, age: age, unsigned: [])
    }

    /// An `m.room.encrypted` envelope.
    static func encrypted(_ id: String, from sender: UserId, age: Int64? = 1_000) -> TestEvent {
        event(id, from: sender, type: "m.room.encrypted", content: ["algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA", "session_id": "S", "device_id": "D"], age: age)
    }

    /// A member event, with `unsigned.prev_content` when a previous membership is given.
    static func member(_ id: String, user: UserId, _ membership: String, previous: String? = nil, name: String? = nil, age: Int64? = 1_000) -> TestEvent {
        var content: [JSONObject.Member] = [JSONObject.Member(key: "membership", value: .string(membership))]
        if let name {
            content.append(JSONObject.Member(key: "displayname", value: .string(name)))
        }
        let unsigned = previous.map { [JSONObject.Member(key: "prev_content", value: ["membership": .string($0)])] } ?? []
        return TestEvent(
            id: try! EventId(id), sender: user, type: "m.room.member", stateKey: user.rawValue, content: .object(JSONObject(members: content)), age: age,
            unsigned: unsigned)
    }

    /// The JSON bytes.
    var raw: [UInt8] {
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "event_id", value: .string(id.rawValue)), JSONObject.Member(key: "type", value: .string(type)),
            JSONObject.Member(key: "sender", value: .string(sender.rawValue)), JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(originTimestamp))),
            JSONObject.Member(key: "content", value: content),
        ]
        if let stateKey {
            members.append(JSONObject.Member(key: "state_key", value: .string(stateKey)))
        }
        var unsignedMembers = unsigned
        if let age {
            unsignedMembers.append(JSONObject.Member(key: "age", value: .number(JSONNumber(age))))
        }
        if !unsignedMembers.isEmpty {
            members.append(JSONObject.Member(key: "unsigned", value: .object(JSONObject(members: unsignedMembers))))
        }
        return JSONValue.object(JSONObject(members: members)).encoded()
    }

    /// The batch form DC merges.
    var batch: BatchEvent {
        BatchEvent(
            id: id, sender: sender, type: try! EventType(type), category: stateKey.map { .state(StateKey($0)) } ?? .message,
            originTimestamp: ServerInstant(milliseconds: originTimestamp), decode: .valid, raw: raw)
    }
}

/// Room facts and placements written the way DC's writers write them: every placement through `TimelineMerge` is
/// followed in its transaction by `ReceiptResolution`, as DC 7.3 step 5 requires of every caller, so a receipt that
/// named an unplaced event takes effect in the transaction that places it, before the ledger reads the room.
extension LedgerFixture {
    /// Creates `room` with the user joined (membership epoch 1), complete members `members` plus the user, and full
    /// state coverage, in a transaction of `origin`.
    func createRoom(_ room: RoomId, members: [UserId], origin: CommitOrigin = .commandImport(.random())) async throws {
        try await write(origin) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(TestMetaInsert.joined, Parameters(nid, OwnMembership.joined.rawValue, Int64(1)), effect: .changes([.membership: [.room(room)]]))
            for user in [Self.me] + members {
                let userNid = try txn.intern(user)
                try txn.execute(TestMemberInsert.joined, Parameters(nid, userNid, user.rawValue), effect: .changes([.membership: [.room(room)]]))
            }
            try txn.execute(TestMemberCountWrite.present, Parameters(nid, Int64(members.count + 1)), effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Creates every room of `rooms` as `createRoom(_:members:origin:)` does, all with `members`, in one transaction.
    func createRooms(_ rooms: [RoomId], members: [UserId], origin: CommitOrigin = .commandImport(.random())) async throws {
        try await createRooms(rooms.map { RoomMembers(room: $0, members: members) }, origin: origin)
    }

    /// Creates every room of `rooms` with its own members as `createRoom(_:members:origin:)` does, all in one
    /// transaction: for a test whose rooms' setup commits are not under test.
    func createRooms(_ rooms: [RoomMembers], origin: CommitOrigin = .commandImport(.random())) async throws {
        try await write(origin) { txn throws(StoreFailure) in
            for room in rooms {
                let nid = try txn.intern(room.room)
                let changes: StatementEffect = .changes([.membership: [.room(room.room)]])
                try txn.execute(TestMetaInsert.joined, Parameters(nid, OwnMembership.joined.rawValue, Int64(1)), effect: changes)
                for user in [Self.me] + room.members {
                    let userNid = try txn.intern(user)
                    try txn.execute(TestMemberInsert.joined, Parameters(nid, userNid, user.rawValue), effect: changes)
                }
                try txn.execute(TestMemberCountWrite.present, Parameters(nid, Int64(room.members.count + 1)), effect: changes)
            }
        }
    }

    /// Sets the user's membership and its epoch, sealing the live end when it enters or leaves `joined` (DC 9.1).
    func setMembership(_ room: RoomId, _ membership: OwnMembership, epoch: Int64, origin: CommitOrigin = .commandImport(.random())) async throws {
        try await write(origin) { txn throws(StoreFailure) in
            try Self.membershipWrite(room, membership, epoch: epoch, in: &txn)
        }
    }

    /// The membership write inside a transaction (a sync segment's own transition, or an intent's outcome).
    static func membershipWrite(_ room: RoomId, _ membership: OwnMembership, epoch: Int64, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(room)
        try txn.execute(TestMembershipUpdate.set, Parameters(nid, membership.rawValue, epoch), effect: .changes([.membership: [.room(room)], .timeline: [.room(room)]]))
    }

    /// Places `events` at the live end as a sync timeline (`limited` with a `prev_batch` records a gap before them).
    @discardableResult
    func sync(
        _ room: RoomId, _ events: [TestEvent], limited: Bool = false, origin: CommitOrigin, attention: AttentionFacts = .none,
        receivedAt: ContinuousClock.Instant? = nil, prepare: (@Sendable (inout WriteTransaction) throws(StoreFailure) -> Void)? = nil
    ) async throws -> MergeReport {
        try await write(origin, attention: attention, receivedAt: receivedAt) { txn throws(StoreFailure) in
            try prepare?(&txn)
            return try Self.syncMerge(room, events, limited: limited, in: &txn)
        }
    }

    /// Places several rooms' timelines in one segment's transaction.
    func syncMany(_ timelines: [RoomTimeline], origin: CommitOrigin, receivedAt: ContinuousClock.Instant? = nil) async throws {
        try await write(origin, receivedAt: receivedAt) { txn throws(StoreFailure) in
            for timeline in timelines {
                _ = try Self.syncMerge(timeline.room, timeline.events, limited: timeline.limited, in: &txn)
            }
        }
    }

    /// The merge of a sync timeline inside a transaction.
    static func syncMerge(_ room: RoomId, _ events: [TestEvent], limited: Bool, in txn: inout WriteTransaction) throws(StoreFailure) -> MergeReport {
        let edges = SyncTimelineEdges(
            limited: limited ? .limited : .notLimited, prevBatch: limited ? try! PaginationToken("p_\(events.first?.id.rawValue ?? "x")") : nil,
            requestedLimit: try! TimelineLimit(1_000), since: try! SyncToken("s0"), epoch: 1)
        let batch = try! ServerOrderedBatch(room: room, events: events.map(\.batch), arrival: .liveSync, edges: .sync(edges))
        let evidence = ContinuityEvidence.ofSync(edges, eventCount: events.count, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
        let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
        try ReceiptResolution.resolve(after: outcome, room: room, account: me, in: &txn)
        switch outcome {
        case .applied(let report): return report
        case .siteGone(let gap): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gap) gone"))
        }
    }

    /// Places `events` (oldest first) into `gap` as a backward page; `closing` ends the page at the gap's other side.
    @discardableResult
    func page(_ room: RoomId, gap: GapID, _ events: [TestEvent], closing: Bool, origin: CommitOrigin, attention: AttentionFacts = .none) async throws -> MergeReport {
        try await write(origin, attention: attention) { txn throws(StoreFailure) in
            let batch = try! ServerOrderedBatch(room: room, events: events.map(\.batch), arrival: .pagination, edges: .page)
            let evidence = ContinuityEvidence.paginationResponse(end: closing ? nil : try! PaginationToken("e_\(events.first?.id.rawValue ?? "x")"), bound: .toBounded)
            let outcome = try TimelineMerge.apply(batch, at: .gap(gap, .backward), evidence: evidence, in: &txn)
            try ReceiptResolution.resolve(after: outcome, room: room, account: Self.me, in: &txn)
            switch outcome {
            case .applied(let report): return report
            case .siteGone(let gone): throw .constraint(ConstraintName(kind: .storeInvariant, detail: "site \(gone) gone"))
            }
        }
    }

    /// Records the user's unthreaded `m.read` receipt at `event`, resolved to its key.
    @discardableResult
    func receipt(_ room: RoomId, at event: EventId, origin: CommitOrigin = .commandImport(.random())) async throws -> DirtySet {
        let context = CommitContext(attention: .none, now: instants.now, receivedAt: instants.now)
        return try await writer.write(origin, context: context) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            let user = try txn.intern(Self.me)
            guard case .interned(let reference) = try txn.lookup(event), let key = try txn.query(TestItemKeyQuery.ofEvent, reference.nid).first else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "receipt at an unplaced event"))
            }
            try txn.execute(TestReceiptWrite.unthreaded, Parameters(nid, user, reference.nid, key), effect: .changes([.receipts: [.room(room)]]))
        }.record.changes
    }

    /// Marks `event` redacted.
    func redact(_ room: RoomId, _ event: EventId, origin: CommitOrigin = .commandImport(.random())) async throws {
        try await write(origin) { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event) else {
                return
            }
            try txn.execute(TestEventWrite.redact, reference.nid, effect: .changes([.redactions: [.event(room, event)], .timeline: [.event(room, event)]]))
        }
    }

    /// Makes `event` decrypt to `type` and `content`, marking `decryption` as EI does, in a transaction whose receipt
    /// and decision instant is `at` (the current instant when `nil`).
    func decrypt(
        _ room: RoomId, _ event: EventId, type: String, content: JSONValue, origin: CommitOrigin = .commandImport(.random()), at instant: ContinuousClock.Instant? = nil
    ) async throws {
        let nid = try await read { snapshot throws(StoreFailure) -> EventNid? in
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return nil
            }
            return reference.nid
        }
        guard let nid else {
            return
        }
        plaintext.decrypt(nid, type: type, content: content)
        try await write(origin, receivedAt: instant, now: instant) { txn throws(StoreFailure) in
            try txn.execute(TestEventWrite.touch, nid, effect: .changes([.decryption: [.event(room, event)]]))
        }
    }

    /// The candidates of `room`.
    func candidates(_ room: RoomId) async throws -> [LedgerCandidate] {
        try await read { snapshot throws(StoreFailure) in try LedgerInspection.candidates(of: room, in: snapshot) }
    }

    /// The candidate of `event`.
    func candidate(_ room: RoomId, _ event: EventId) async throws -> LedgerCandidate? {
        let nid = try await eventNid(event)
        return try await candidates(room).first { $0.event == nid }
    }

    /// Every presented row with its request.
    func presented() async throws -> [PresentedNotification] {
        try await read { snapshot throws(StoreFailure) in
            try LedgerInspection.presented(in: snapshot).map { row throws(StoreFailure) in
                PresentedNotification(row: row, request: try LedgerInspection.request(of: row, in: snapshot))
            }
        }
    }

    /// The event integer of `event`.
    func eventNid(_ event: EventId) async throws -> EventNid? {
        try await read { snapshot throws(StoreFailure) -> EventNid? in
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return nil
            }
            return reference.nid
        }
    }

    /// The main-sequence key of a placed event.
    func itemKey(_ event: EventId) async throws -> [UInt8]? {
        try await read { snapshot throws(StoreFailure) -> [UInt8]? in
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                return nil
            }
            return try snapshot.query(TestItemKeyQuery.ofEvent, reference.nid).first
        }
    }

    /// The room integer of `room`.
    func roomNid(_ room: RoomId) async throws -> RoomNid? {
        try await read { snapshot throws(StoreFailure) -> RoomNid? in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return nil
            }
            return nid
        }
    }

    /// The gaps of the room's main sequence, oldest first.
    func gaps(_ room: RoomId) async throws -> [GapID] {
        try await read { snapshot throws(StoreFailure) in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return []
            }
            return try snapshot.query(TestGapsQuery.ofRoom, nid).map { try! GapID($0) }
        }
    }
}

/// A room to create with its other members.
struct RoomMembers: Sendable {
    /// The room.
    let room: RoomId
    /// Its members besides the user.
    let members: [UserId]
}

/// One room's timeline of a sync segment.
struct RoomTimeline: Sendable {
    /// The room.
    let room: RoomId
    /// Its events, oldest first.
    let events: [TestEvent]
    /// Whether the timeline is limited (a gap before it).
    let limited: Bool
}

/// One presented row with its decoded request.
struct PresentedNotification: Sendable {
    /// The row.
    let row: PresentedRow
    /// Its request while live.
    let request: PresentationRequest?
}

/// Inserts a joined room's `room_meta`: sealed live end, full state, complete members.
enum TestMetaInsert: StoreStatement {
    /// The row.
    case joined

    /// Room, membership, epoch.
    typealias Bindings = Parameters<RoomNid, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_meta (room_nid, own_membership, membership_epoch, room_epoch, live_state, live_epoch, state_coverage,
                               state_stale_reason, state_coverage_commit, member_coverage, member_coverage_commit,
                               member_partial_reason, bootstrap, last_stream_commit, live_gap_seq)
        VALUES (?1, ?2, ?3, ?3, 1, NULL, 2, NULL, 0, 2, 0, NULL, 1, 0, 0)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Inserts a joined member without a display name.
enum TestMemberInsert: StoreStatement {
    /// The row.
    case joined

    /// Room, user, user ID.
    typealias Bindings = Parameters<RoomNid, UserNid, String>

    /// The SQL.
    var sql: StaticString {
        "INSERT OR REPLACE INTO room_member (room_nid, user_nid, user_id, membership, display_name, avatar_mxc, name_fold) VALUES (?1, ?2, ?3, 1, NULL, NULL, NULL)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a room's member count.
enum TestMemberCountWrite: StoreStatement {
    /// The row.
    case present

    /// Room, count.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO room_member_count (room_nid, present) VALUES (?1, ?2)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Sets the user's membership and epochs, sealing the live end.
enum TestMembershipUpdate: StoreStatement {
    /// The update.
    case set

    /// Room, membership, epoch.
    typealias Bindings = Parameters<RoomNid, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        "UPDATE room_meta SET own_membership = ?2, membership_epoch = ?3, room_epoch = ?3, live_state = 1, live_epoch = NULL WHERE room_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the user's unthreaded `m.read` receipt.
enum TestReceiptWrite: StoreStatement {
    /// The row.
    case unthreaded

    /// Room, user, event, resolved key.
    typealias Bindings = Parameters<RoomNid, UserNid, EventNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO receipt (room_nid, user_nid, receipt_type, raw_type, thread, thread_root_nid, event_nid, receipt_ts, resolved_key,
                                        updated_commit)
        VALUES (?1, ?2, 1, 'm.read', 1, -1, ?3, NULL, ?4, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes of event rows.
enum TestEventWrite: StoreStatement {
    /// Marks an event redacted by itself.
    case redact
    /// Changes nothing (a mark carrier).
    case touch

    /// The event.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .redact: "UPDATE event SET redaction = 2, redacted_by = ?1 WHERE event_nid = ?1"
        case .touch: "UPDATE event SET redaction = redaction WHERE event_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads an event's item key.
enum TestItemKeyQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The key.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT order_key FROM timeline_item WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads a room's main gaps.
enum TestGapsQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The gap ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT g.gap_id FROM timeline_gap AS g JOIN timeline_sequence AS s ON s.sequence_id = g.sequence_id
        JOIN timeline_item AS ti ON ti.gap_id = g.gap_id WHERE s.room_nid = ?1 AND s.role = 1 ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
