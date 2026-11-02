import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import Foundation

/// A fresh account store with DC's modules, cloned from the process's template, its writer and one reader pool every
/// read shares, and the room-state entry points for one account, `@me:example.org`.
struct RoomStateHarness {
    /// The account whose own membership the tests drive.
    static let account = try! UserId("@me:example.org")
    /// The store.
    let fixture: SchemaFixture
    /// The fenced writer.
    let writer: FencedWriter
    /// The one reader pool of every read.
    let readers: ReaderPool
    /// The state ingest for `account`.
    let ingest: RoomStateIngest
    /// The room facts for `account`.
    let facts: RoomFacts

    /// A new store.
    static func make() async throws -> RoomStateHarness {
        let fixture = try await SchemaFixture.templated()
        return RoomStateHarness(
            fixture: fixture, writer: try await fixture.writer(), readers: try fixture.readers(), ingest: RoomStateIngest(account: account),
            facts: RoomFacts(account: account))
    }

    /// Applies `delta` in one commit, inside the room's savepoint as the batch applier does.
    @discardableResult
    func apply(_ delta: RoomDelta, from delivery: StateDelivery = .stream(.incremental(.unobserved))) async throws -> RoomStateOutcome {
        let ingest = ingest
        return try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in try ingest.apply(delta, from: delivery, in: &txn) }
        }
    }

    /// Applies one state part in one commit.
    @discardableResult
    func apply(_ part: RoomStatePart, scope: SnapshotScope) async throws -> StatePartOutcome {
        let ingest = ingest
        return try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try ingest.apply(part, scope: scope, from: .stream(.incremental(.unobserved)), in: &txn)
        }
    }

    /// Applies a definitive own membership in one commit.
    @discardableResult
    func applyOwnMembership(_ membership: OwnMembership, room: RoomId) async throws -> OwnMembershipDecision {
        let ingest = ingest
        return try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try ingest.applyOwnMembership(membership, room: room, in: &txn)
        }
    }

    /// Runs `body` in one commit and returns its value.
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await SchemaFixture.write(writer, body)
    }

    /// Runs `body` on a snapshot of the harness's reader pool.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// The room's state rows as `type|state_key -> event_id validity source`, ordered by key.
    func stateRows(_ room: RoomId) async throws -> [String] {
        try await read { txn throws(StoreFailure) in
            try txn.query(StateRowsProbe.byRoom, room.rawValue).map(\.line)
        }
    }

    /// The room's metadata.
    func meta(_ room: RoomId) async throws -> RoomPresence {
        try await read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(room) else {
                return .unseen
            }
            return try RoomMetaStore.presence(of: nid, in: txn)
        }
    }

    /// The commit the store is at.
    func commit() async throws -> CommitSeq {
        try await read { txn throws(StoreFailure) in txn.version.commitSeq }
    }
}

/// Builders of events, blocks and deltas from JSON text.
enum RoomEvents {
    /// The room most tests use.
    static let room = try! RoomId("!room:example.org")

    /// A state event of `room` decoded from its fields.
    static func state(
        _ type: String, _ key: String, _ content: String, id: String, sender: String = "@alice:example.org", in room: RoomId = room
    ) throws -> Decoded<TimelineEvent> {
        try decode(
            """
            {"event_id":"\(id)","type":"\(type)","state_key":"\(key)","sender":"\(sender)","origin_server_ts":1700000000000,\
            "content":\(content)}
            """, in: room)
    }

    /// A message event of `room`.
    static func message(id: String, sender: String = "@alice:example.org", in room: RoomId = room) throws -> Decoded<TimelineEvent> {
        try decode(
            """
            {"event_id":"\(id)","type":"m.room.message","sender":"\(sender)","origin_server_ts":1700000000000,\
            "content":{"msgtype":"m.text","body":"hi"}}
            """, in: room)
    }

    /// An event decoded from raw JSON text with `room` as its container.
    static func decode(_ json: String, in room: RoomId = room) throws -> Decoded<TimelineEvent> {
        TimelineEvent.decode(try JSONDocument.parse(Array(json.utf8)).root, room: .container(room))
    }

    /// A `rooms.join` delta.
    static func join(_ state: RoomStateUpdate, timeline: [Decoded<TimelineEvent>] = [], in room: RoomId = room) throws -> RoomDelta {
        try delta(.join, state, timeline: timeline, in: room)
    }

    /// A delta of any section.
    static func delta(
        _ section: MembershipSection, _ state: RoomStateUpdate, timeline: [Decoded<TimelineEvent>] = [], in room: RoomId = room
    ) throws -> RoomDelta {
        RoomDelta(
            room: room, section: section, state: state,
            timeline: TimelineBatch(events: timeline, limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)),
            receipts: [], accountData: [], hints: .none)
    }

    /// `state_after` as a delta.
    static func after(_ events: [Decoded<TimelineEvent>]) -> RoomStateUpdate {
        .after(StateBlock(events: events), scope: .delta)
    }

    /// `state_after` as a complete snapshot of every type with every member.
    static func fullSnapshot(_ events: [Decoded<TimelineEvent>]) -> RoomStateUpdate {
        .after(StateBlock(events: events), scope: .complete(types: StateTypeSelection(types: .all, members: .complete)))
    }

    /// Legacy `state` followed by the timeline, as a delta.
    static func legacy(_ events: [Decoded<TimelineEvent>]) -> RoomStateUpdate {
        .beforeThenTimeline(StateBlock(events: events), scope: .delta)
    }

    /// The state of a small room created by Alice, joined by her and the account: create (version 11), power
    /// levels, join rules, history visibility, name, topic, a custom key and both members.
    static func baseRoom(in room: RoomId = room, encryption: Bool = false) throws -> [Decoded<TimelineEvent>] {
        try [
            state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create", in: room),
            state("m.room.member", "@alice:example.org", #"{"membership":"join","displayname":"Alice"}"#, id: "$alice", in: room),
            state("m.room.power_levels", "", #"{"users":{"@alice:example.org":100}}"#, id: "$power", in: room),
            state("m.room.join_rules", "", #"{"join_rule":"invite"}"#, id: "$rules", in: room),
            state("m.room.history_visibility", "", #"{"history_visibility":"shared"}"#, id: "$visibility", in: room),
            state("m.room.name", "", #"{"name":"Base"}"#, id: "$name", in: room),
            state("m.room.topic", "", #"{"topic":"First"}"#, id: "$topic", in: room),
            state("org.example.custom", "k", #"{"v":1}"#, id: "$custom", in: room),
            state("m.room.member", "@me:example.org", #"{"membership":"join","displayname":"Me"}"#, id: "$me", in: room),
        ] + (encryption ? [state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption", in: room)] : [])
    }
}

/// Reads a room's state rows with their event IDs, by room ID.
enum StateRowsProbe: StoreQuery {
    /// Every row of the room, ordered by key.
    case byRoom

    /// The room ID.
    typealias Bindings = String
    /// One row.
    typealias Row = StateRowLine

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.type, s.state_key, e.event_id, s.validity, s.source FROM room_state AS s
        JOIN event_ref AS e ON e.event_nid = s.event_nid JOIN room_ref AS r ON r.room_nid = s.room_nid
        WHERE r.room_id = ? ORDER BY s.type, s.state_key
        """
    }
    /// The sync module.
    var module: SchemaModuleID { SyncModule.id }
}

/// One state row as text.
struct StateRowLine: Sendable, SQLRowDecodable {
    /// `type|state_key -> event_id validity source`.
    let line: String

    /// Decodes the row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let validity = try row.code(FabricStore.StateContentValidity.self, 3)
        let source = try row.code(StateSource.self, 4)
        line = "\(try row.text(0))|\(try row.text(1)) -> \(try row.text(2)) \(validity) \(source)"
    }
}

extension Decoded where Value == TimelineEvent {
    /// The event ID of a valid event, empty for any other item.
    var eventIdText: String {
        guard case .valid(let event, _) = self else {
            return ""
        }
        return event.eventId.rawValue
    }
}

extension StateKeyReading {
    /// The absence a reading reports, `nil` for a content.
    var absence: StateKeyAbsence? {
        guard case .absent(let absence) = self else {
            return nil
        }
        return absence
    }
}
