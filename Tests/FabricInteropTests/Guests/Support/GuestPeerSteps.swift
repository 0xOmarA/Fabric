import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricWork
import Foundation

/// The rooms, sends and store reads of the guest interop scenarios.
enum GuestPeerSteps {
    /// A room `member` creates that allows guests, encrypted when asked, with `invite` invited and `direct` set as asked.
    static func room(
        as member: TestAccount, encrypted: Bool, invite: [UserId] = [], direct: Bool = false, in scenario: GuestPeerScenario
    ) async throws -> RoomId {
        var state: [JSONValue] = [["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]]]
        if encrypted {
            state.append(["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]])
        }
        let body: JSONValue = [
            "preset": direct ? "private_chat" : "public_chat", "is_direct": .bool(direct), "invite": .array(invite.map { .string($0.rawValue) }),
            "initial_state": .array(state),
        ]
        let text = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: member)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// Joins `room` through the account's production membership command and waits until its store shows it joined.
    static func join(_ room: RoomId, as owned: OwnedAccount) async throws {
        try await owned.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)))
        let readers = try owned.readers()
        _ = try await eventuallyFinds("the store shows the room joined", timeout: .seconds(60)) {
            try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(PeerJoinedProbe.joined, room.rawValue) }.value.first
        }
    }

    /// Waits until the account's store shows `user` joined to `room`.
    static func waitForMember(_ user: UserId, joinedIn room: RoomId, of owned: OwnedAccount) async throws {
        let readers = try owned.readers()
        _ = try await eventuallyFinds("the store shows the member joined", timeout: .seconds(60)) {
            try await readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(PeerMemberProbe.joined, Parameters(room.rawValue, user.rawValue))
            }.value.first
        }
    }

    /// Waits until the account's store reads `room` as a direct chat (`room_summary.directness` 2), so a request to
    /// the other member goes into it.
    static func waitForDirect(_ room: RoomId, of owned: OwnedAccount) async throws {
        let readers = try owned.readers()
        _ = try await eventuallyFinds("the store reads the room as direct", timeout: .seconds(60)) {
            try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(PeerDirectProbe.direct, room.rawValue) }.value.first
        }
    }

    /// Waits until the account's store holds `rooms` as joined or invited.
    static func waitForRooms(_ rooms: [RoomId], of owned: OwnedAccount) async throws {
        let reads = GuestStoreReads(paths: owned.mac.paths, profile: .host)
        let account = owned.account
        _ = try await eventuallyFinds("the store holds the rooms", timeout: .seconds(60)) {
            let held = try await reads.joinedOrInvitedRooms(of: account)
            return Set(rooms).isSubset(of: Set(held)) ? held : nil
        }
    }

    /// A text message's command in `room`.
    static func text(_ body: String, in room: RoomId) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
    }

    /// Sends `body` through the account's production send.
    static func send(_ body: String, in room: RoomId, as owned: OwnedAccount) async throws {
        try await owned.submit(try text(body, in: room), lane: .serial(.room(room)))
    }

    /// Waits until the account's store holds a decryption of `event`; its body.
    static func waitForDecryption(_ event: EventId, of owned: OwnedAccount, timeout: Duration = .seconds(60)) async throws -> String {
        let readers = try owned.readers()
        return try await eventuallyFinds("the store decrypted \(event.rawValue)", timeout: timeout) {
            try await readers.read { snapshot throws(StoreFailure) in try decryptedBody(event, snapshot) }.value
        }
    }

    /// The decrypted body of `event`, when the store holds a decryption of it.
    static func decryptedBody(_ event: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .interned(let reference) = try snapshot.lookup(event),
            case .decrypted(let decrypted) = try DecryptedPayloadReader().read(reference.nid, in: snapshot),
            let contents = try? decrypted.payload.contents()
        else {
            return nil
        }
        return try? contents.content.document().root.decode(String.self, at: "body")
    }

    /// Whether the store has placed `event` in `room`'s main sequence.
    static func isPlaced(_ event: EventId, in room: RoomId, of owned: OwnedAccount) async throws -> Bool {
        let readers = try owned.readers()
        return try await readers.read { snapshot throws(StoreFailure) in
            try !snapshot.query(PeerPlacedProbe.placed, Parameters(event.rawValue, room.rawValue)).isEmpty
        }.value
    }

    /// The thread order of `root` in the store.
    static func threadOrder(of root: EventId, in owned: OwnedAccount) async throws -> [String] {
        let readers = try owned.readers()
        return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(PeerThreadProbe.order, root.rawValue) }.value
    }

    /// The thread gaps of `root` in the store.
    static func threadGaps(of root: EventId, in owned: OwnedAccount) async throws -> [Int64] {
        let readers = try owned.readers()
        return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(PeerGapProbe.ofRoot, root.rawValue) }.value
    }

    /// The kinds of the store's intents that ended refused by the guest rule (a guest owner that composes work outside
    /// the module's list is a defect the coordinator only backstops, PN 1.3.7).
    static func guestRefusals(of owned: OwnedAccount) async throws -> [String] {
        let readers = try owned.readers()
        return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(PeerRefusalProbe.refused, NoBindings()) }.value
    }

    /// The store's key-request rows and `e2ee.requestKey` intents.
    static func keyRequests(of owned: OwnedAccount) async throws -> Int64 {
        let readers = try owned.readers()
        return try await readers.read { snapshot throws(StoreFailure) in
            (try snapshot.query(PeerCountProbe.keyRequests, NoBindings()).first ?? 0) + (try snapshot.query(PeerWorkProbe.requestKeyIntents, NoBindings()).first ?? 0)
        }.value
    }
}

/// nio commands of the guest interop scenarios beyond the base wrapper.
extension NioPeer {
    /// Sends `content` of `type` (encrypted when the room is) and returns its ID.
    @discardableResult
    func sendEvent(_ type: String, _ content: JSONValue, to room: RoomId) async throws -> EventId {
        try await peer.send("send_event", ["room": .string(room.rawValue), "type": .string(type), "content": content]).decode(EventId.self, at: "event_id")
    }

    /// Sends a reply into the thread of `root`.
    @discardableResult
    func sendThreadReply(_ body: String, root: EventId, to room: RoomId) async throws -> EventId {
        try await sendEvent(
            "m.room.message",
            [
                "msgtype": "m.text", "body": .string(body),
                "m.relates_to": [
                    "rel_type": "m.thread", "event_id": .string(root.rawValue), "is_falling_back": true, "m.in_reply_to": ["event_id": .string(root.rawValue)],
                ],
            ], to: room)
    }

    /// Sends `body` into `room` in a Megolm session of its own whose key nio keeps from `device` of `user`
    /// (`ext_sync_keys.py`); the event and its session.
    func sendWithheld(_ body: String, to room: RoomId, from user: UserId, device: DeviceId) async throws -> PeerWithheld {
        let result = try await peer.send(
            "ext_sync_send_withheld",
            [
                "room": .string(room.rawValue), "count": 1, "user_id": .string(user.rawValue), "device_id": .string(device.rawValue),
                "bodies": [.string(body)],
            ])
        let sent = try result.member("sent").elements()
        guard let first = sent.first else {
            throw HarnessFailure.malformed(what: "ext_sync_send_withheld result", reason: "nothing sent")
        }
        return PeerWithheld(event: try first.decode(EventId.self, at: "event_id"), session: try first.decode(String.self, at: "session_id"))
    }

    /// Releases the kept key of `message` to `device` of `user` over nio's Olm session.
    func releaseWithheld(_ message: PeerWithheld, to user: UserId, device: DeviceId) async throws {
        _ = try await peer.send(
            "ext_sync_release_held",
            ["session_ids": [.string(message.session)], "user_id": .string(user.rawValue), "device_id": .string(device.rawValue)])
    }

    /// Sends one plaintext to-device event of `type` to `device` of `user` (`ext_ei_verify_send`).
    func sendToDevice(_ type: String, to user: UserId, device: DeviceId, content: JSONValue) async throws {
        _ = try await peer.send(
            "ext_ei_verify_send", ["type": .string(type), "user": .string(user.rawValue), "device": .string(device.rawValue), "content": content])
    }

    /// Syncs once and returns the types of every to-device event nio captured and has not handed out yet.
    func drainToDevice() async throws -> [String] {
        let result = try await peer.send("ext_ei_verify_drain", ["timeout_s": 1])
        return try result.member("events").elements().map { try $0.decode(String.self, at: "type") }
    }
}

/// A message nio sent in a Megolm session whose key it kept from one device.
struct PeerWithheld: Sendable, Equatable {
    /// The event.
    let event: EventId
    /// The Megolm session's ID.
    let session: String
}

/// Whether an event is placed in a room's main sequence.
private enum PeerPlacedProbe: StoreQuery {
    /// By event and room ID.
    case placed

    /// The event and room IDs.
    typealias Bindings = Parameters<String, String>
    /// An event ID.
    typealias Row = String

    /// The SQL: role 1 is `main`.
    var sql: StaticString {
        """
        SELECT er.event_id FROM timeline_item AS ti JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id AND ts.role = 1
        JOIN event_ref AS er ON er.event_nid = ti.event_nid JOIN room_ref AS r ON r.room_nid = ts.room_nid
        WHERE er.event_id = ?1 AND r.room_id = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread's replies in order.
private enum PeerThreadProbe: StoreQuery {
    /// By the root's event ID.
    case order

    /// The root's event ID.
    typealias Bindings = String
    /// An event ID.
    typealias Row = String

    /// The SQL: kind 1 is an event item.
    var sql: StaticString {
        """
        SELECT er.event_id FROM thread_item AS ti JOIN event_ref AS er ON er.event_nid = ti.event_nid
        JOIN event_ref AS root ON root.event_nid = ti.root_nid WHERE root.event_id = ?1 AND ti.kind = 1 ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread's gaps.
private enum PeerGapProbe: StoreQuery {
    /// By the root's event ID.
    case ofRoot

    /// The root's event ID.
    typealias Bindings = String
    /// A gap's ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT g.gap_id FROM thread_gap AS g JOIN event_ref AS er ON er.event_nid = g.root_nid WHERE er.event_id = ?1 ORDER BY g.gap_id"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The store's key-request rows.
private enum PeerCountProbe: StoreQuery {
    /// `key_request` rows.
    case keyRequests

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM key_request" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The store's `e2ee.requestKey` intents.
private enum PeerWorkProbe: StoreQuery {
    /// Every one, in any state.
    case requestKeyIntents

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM intent WHERE kind = 'e2ee.requestKey'" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Whether the store holds a room as joined.
private enum PeerJoinedProbe: StoreQuery {
    /// By room ID.
    case joined

    /// The room ID.
    typealias Bindings = String
    /// The room ID.
    typealias Row = String

    /// The SQL: own membership 1 is `joined`.
    var sql: StaticString {
        "SELECT r.room_id FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE m.own_membership = 1 AND r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether a user is a joined member of a room.
private enum PeerMemberProbe: StoreQuery {
    /// By room and user ID.
    case joined

    /// The room and user IDs.
    typealias Bindings = Parameters<String, String>
    /// The user ID.
    typealias Row = String

    /// The SQL: membership 1 is `join`.
    var sql: StaticString {
        """
        SELECT u.user_id FROM room_member AS m JOIN room_ref AS r ON r.room_nid = m.room_nid JOIN user_ref AS u ON u.user_nid = m.user_nid
        WHERE r.room_id = ?1 AND u.user_id = ?2 AND m.membership = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether the store reads a room as direct.
private enum PeerDirectProbe: StoreQuery {
    /// By room ID.
    case direct

    /// The room ID.
    typealias Bindings = String
    /// The room ID.
    typealias Row = String

    /// The SQL: directness 2 is a direct chat.
    var sql: StaticString {
        "SELECT r.room_id FROM room_summary AS s JOIN room_ref AS r ON r.room_nid = s.room_nid WHERE r.room_id = ?1 AND s.directness = 2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The store's intents that ended with the guest rule's refusal.
private enum PeerRefusalProbe: StoreQuery {
    /// Every one's kind.
    case refused

    /// No parameters.
    typealias Bindings = NoBindings
    /// The kind.
    typealias Row = String

    /// The SQL: state 5 is `failed`.
    var sql: StaticString { "SELECT kind FROM intent WHERE state = 5 AND terminal_reason LIKE '%M_GUEST_ACCESS_FORBIDDEN%'" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
