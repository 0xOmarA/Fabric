import FabricCore
import FabricJSON
import FabricSearch
import FabricStore

/// The rows the server search and the server-notices rule read beside the index (DC 14.2, 14.9): a room's
/// encryption state, its stored `m.tag`, state events a server result can be, and a page of results read back as
/// hits the way the agents' server search reads them.
extension SearchStore {
    /// Records `room`'s encryption state as DC's state writer does; `nil` removes the row (unknown encryption).
    func setEncryption(_ state: RoomEncryptionState?, of room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let effect = StatementEffect.changes([.roomState: [.room(room)]])
            try txn.execute(EncryptionRowWrite.clear, roomNid, effect: effect)
            switch state {
            case .unencrypted: try txn.execute(EncryptionRowWrite.unencrypted, roomNid, effect: effect)
            case .encrypted: try txn.execute(EncryptionRowWrite.encrypted, roomNid, effect: effect)
            case .none: break
            }
        }
    }

    /// Stores `tags` as `room`'s `m.tag` account data, as sync's room account data ingest does; an empty list stores a
    /// document without tags.
    func setTags(_ tags: [String], of room: RoomId) async throws {
        let members = tags.map { JSONObject.Member(key: JSONKey($0), value: .object(JSONObject())) }
        let content = JSONValue.object(JSONObject(members: [.init(key: "tags", value: .object(JSONObject(members: members)))])).encoded()
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            try txn.execute(TagDocumentWrite.upsert, Parameters(roomNid, content), effect: .changes([.accountData: [.room(room)]]))
        }
    }

    /// Stores `event` as `room`'s current state of its type with the empty state key, as a server search's island
    /// holds a returned `m.room.name` or `m.room.topic` change.
    func storeState(_ event: TestEvent, in room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let reference = try txn.intern(event.id, receivedIn: roomNid)
            let sender = try txn.intern(event.sender)
            try txn.execute(
                TimedStateEventWrite.event,
                Parameters(reference.nid, roomNid, sender, event.type, event.timestamp, event.raw, Int64(event.raw.count)),
                effect: .changes([.roomState: [.room(room)], .timeline: [.room(room), .event(room, event.id)]]))
            try txn.execute(
                CurrentStateWrite.current, Parameters(roomNid, event.type, "", reference.nid), effect: .changes([.roomState: [.room(room)]]))
        }
    }

    /// The hits of a server page holding `events` of `room` in that order, with `highlights`, read by event ID on this
    /// store (`ServerSearchHitReader`, as the agents' server search reads them).
    func serverHits(of events: [TestEvent], in room: RoomId, highlights: [String] = []) async throws -> [SearchHit] {
        let page = ServerSearchPage(
            results: events.map { ServerSearchResult(event: $0.id, room: room, originServerTimestamp: $0.timestamp) },
            highlights: highlights.map(UserText.init), receiveLimit: Self.receiveLimit, continuation: .end)
        return try await ServerSearchHitReader(readers: readers, plaintext: plaintext).hits(of: page)
    }

    /// The rooms of `scope` a server search would name, read as the agents' server search reads them.
    func eligibleRooms(in scope: SearchScope) async throws -> [RoomId] {
        try await read { snapshot throws(StoreFailure) in try ServerSearchRooms.eligible(in: scope, snapshot: snapshot) }
    }
}

extension TestEvent {
    /// An `m.server_notice` message of `type` `m.server_notice.usage_limit_reached`.
    static func notice(_ name: String, _ body: String, at timestamp: Int64) -> TestEvent {
        TestEvent(id: TestIDs.event(name), type: "m.room.message", timestamp: timestamp, content: noticeContent(body))
    }

    /// The content of an `m.server_notice` message.
    static func noticeContent(_ body: String) -> JSONValue {
        [
            "msgtype": "m.server_notice", "body": .string(body), "server_notice_type": "m.server_notice.usage_limit_reached",
            "admin_contact": "mailto:admin@fabric.test", "limit_type": "monthly_active_user",
        ]
    }

    /// An `m.room.name` change to `name`.
    static func roomName(_ id: String, _ name: String, at timestamp: Int64) -> TestEvent {
        TestEvent(id: TestIDs.event(id), type: "m.room.name", timestamp: timestamp, content: ["name": .string(name)])
    }

    /// An `m.room.topic` change whose `topic` is `plain` and whose `m.topic` has an HTML rendering, then a `text/plain`
    /// one of `rich`.
    static func roomTopic(_ id: String, plain: String, rich: String, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id: TestIDs.event(id), type: "m.room.topic", timestamp: timestamp,
            content: [
                "topic": .string(plain),
                "m.topic": ["m.text": [["mimetype": "text/html", "body": .string("<b>\(rich)</b>")], ["body": .string(rich)]]],
            ])
    }
}

/// `room_encryption` rows of a test room.
enum EncryptionRowWrite: StoreStatement {
    /// Removes the row.
    case clear
    /// Confirmed unencrypted.
    case unencrypted
    /// Confirmed encrypted with Megolm.
    case encrypted

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL; an encrypted row names its settings event by the room's own number, which no test reads.
    var sql: StaticString {
        switch self {
        case .clear: "DELETE FROM room_encryption WHERE room_nid = ?"
        case .unencrypted:
            """
            INSERT INTO room_encryption (room_nid, state, confirmed_by, confirmed_commit, algorithm, settings_event_nid, downgrade,
              rotation_period_ms, rotation_period_msgs)
            VALUES (?1, 1, 1, 1, NULL, NULL, 1, NULL, NULL)
            """
        case .encrypted:
            """
            INSERT INTO room_encryption (room_nid, state, confirmed_by, confirmed_commit, algorithm, settings_event_nid, downgrade,
              rotation_period_ms, rotation_period_msgs)
            VALUES (?1, 2, 1, 1, 'm.megolm.v1.aes-sha2', ?1, 1, NULL, NULL)
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's `m.tag` document.
enum TagDocumentWrite: StoreStatement {
    /// Insert or replace.
    case upsert

    /// room, content bytes.
    typealias Bindings = Parameters<RoomNid, [UInt8]>

    /// The SQL; stamped with the pending commit as every account-data writer stamps it.
    var sql: StaticString {
        """
        INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit)
        VALUES (2, ?1, 'm.tag', ?2, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (scope, room_nid, type) DO UPDATE SET content = ?2,
          updated_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A state event with its own `origin_server_ts`, entered in the timeline as a server search's island holds it.
enum TimedStateEventWrite: StoreStatement {
    /// The insert.
    case event

    /// event, room, sender, type, timestamp, bytes, size.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, Int64, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?1, ?2, ?3, ?4, '', ?5, 1, 1, NULL, ?6, ?7, 1, 1, 2)
        ON CONFLICT (event_nid) DO NOTHING
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
