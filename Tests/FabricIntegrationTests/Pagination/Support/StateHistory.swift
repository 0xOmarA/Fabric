import CryptoKit
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import Foundation

/// A room whose history holds state that later state supersedes, and the digest of the room's live state that
/// back-pagination must leave alone (DC 7.4, C23): the state map and every row derived from current state.
extension HistoryFixture {
    /// Writes `rounds` rounds of five events into `room`: Alice renames the room, changes its topic and Bob's power
    /// level, Bob writes a message, and Carol joins (even rounds) or leaves (odd rounds) the public room. The final
    /// state is then written once more (name, topic, power levels, Carol joined) and Bob writes the live end, so
    /// every state event of the rounds is superseded. Returns the rounds' state event IDs in send order.
    func writeStateHistory(rounds: Int, in room: RoomId) async throws -> [EventId] {
        let carol = try await net.instance.registerUser(prefix: "carol")
        try await sendState("m.room.join_rules", content: ["join_rule": "public"], in: room)
        var state: [EventId] = []
        for round in 0..<rounds {
            state.append(try await sendState("m.room.name", content: ["name": .string("name \(round)")], in: room))
            state.append(try await sendState("m.room.topic", content: ["topic": .string("topic \(round)")], in: room))
            state.append(try await sendState("m.room.power_levels", content: powerLevels(bob: round % 50), in: room))
            _ = try await bob.sendText("history \(round)", to: room)
            if round.isMultiple(of: 2) {
                state.append(try await membership(of: carol, path: "/_matrix/client/v3/join/\(room.rawValue)", in: room))
            } else {
                state.append(try await membership(of: carol, path: "/_matrix/client/v3/rooms/\(room.rawValue)/leave", in: room))
            }
        }
        try await sendState("m.room.name", content: ["name": "Lounge"], in: room)
        try await sendState("m.room.topic", content: ["topic": "The final topic"], in: room)
        try await sendState("m.room.power_levels", content: powerLevels(bob: 75), in: room)
        if !rounds.isMultiple(of: 2) {
            _ = try await membership(of: carol, path: "/_matrix/client/v3/join/\(room.rawValue)", in: room)
        }
        _ = try await bob.sendText("live end", to: room)
        return state
    }

    /// The digest of `room`'s live state as Alice's store holds it.
    func liveStateDigest(of room: RoomId) async throws -> LiveStateDigest {
        let state = try await storedState(of: room)
        let derived = try await read { snapshot throws(StoreFailure) in
            var rows: [String] = []
            for query in LiveStateQuery.allCases {
                rows += try snapshot.query(query, room.rawValue).map { "\(query): \($0)" }
            }
            return rows
        }.sorted()
        return LiveStateDigest(state: state, derived: derived)
    }

    /// Pages `room`'s history back through the pagination controller, one visible-gap demand per round, until main
    /// has no gap left or `rounds` demands were made; returns each demand's result.
    func paginateToRoomStart(_ room: RoomId, rounds: Int) async throws -> [PaginationResult] {
        var results: [PaginationResult] = []
        for _ in 0..<rounds {
            guard let gap = try await storedOrder(of: room).mainGaps.first.flatMap(GapIDs.parse) else {
                break
            }
            results.append(await controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(500))))
        }
        return results
    }

    /// Puts a state event as Alice straight to tuwunel and returns its ID.
    @discardableResult
    private func sendState(_ type: String, content: JSONValue, in room: RoomId) async throws -> EventId {
        let response = try await net.instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/\(type)/", body: content), as: net.alice
        ).requiring(status: 200..<300, path: "state")
        return try EventId(try response.document().root.decode(String.self, at: "event_id"))
    }

    /// Carol's join or leave through `path`, and the member event it wrote, read back from `/state`.
    private func membership(of carol: TestAccount, path: String, in room: RoomId) async throws -> EventId {
        _ = try await net.instance.request(RawAdminRequest(method: .post, path: path, body: [:]), as: carol)
            .requiring(status: 200..<300, path: "membership")
        let response = try await net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.member/\(carol.userID.rawValue)", query: ["format": "event"]),
            as: net.alice
        ).requiring(status: 200..<300, path: "member state")
        return try EventId(try response.document().root.decode(String.self, at: "event_id"))
    }

    /// Power levels that give Bob `level`; Alice keeps her rights as the room's creator, whom room version 12 does
    /// not allow in `users`.
    private func powerLevels(bob level: Int) -> JSONValue {
        ["users": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(bob.account.userID.rawValue), value: .number(JSONNumber(level)))]))]
    }
}

/// A room's live state as the store holds it: the state map (`type|state_key|event_id`) and every row derived from
/// current state (members, member count, display names, encryption, the summary's name, kind and directness, and
/// the room's membership and coverage), each as text.
struct LiveStateDigest: Sendable, Equatable, CustomStringConvertible {
    /// The state map, sorted.
    let state: [String]
    /// The derived rows, sorted.
    let derived: [String]

    /// The SHA-256 of both lists, the value two digests compare by in a failure message.
    var description: String {
        let text = (state + ["--"] + derived).joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }.joined()
    }
}

/// The rows derived from a room's current state, each as one text column.
enum LiveStateQuery: StoreQuery, CaseIterable, CustomStringConvertible {
    /// `room_member`.
    case members
    /// `room_member_count`.
    case memberCount
    /// `member_display`.
    case displayNames
    /// `room_encryption`.
    case encryption
    /// The state-derived columns of `room_summary`.
    case summary
    /// The state-derived columns of `room_meta`.
    case meta

    /// The room ID.
    typealias Bindings = String
    /// One row as text.
    typealias Row = String

    /// The table's name in the digest.
    var description: String {
        switch self {
        case .members: "room_member"
        case .memberCount: "room_member_count"
        case .displayNames: "member_display"
        case .encryption: "room_encryption"
        case .summary: "room_summary"
        case .meta: "room_meta"
        }
    }

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .members:
            """
            SELECT user_id || '|' || membership || '|' || COALESCE(display_name, '-') || '|' || COALESCE(avatar_mxc, '-') FROM room_member
            WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
            """
        case .memberCount:
            "SELECT CAST(present AS TEXT) FROM room_member_count WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)"
        case .displayNames:
            """
            SELECT CAST(user_nid AS TEXT) || '|' || name FROM member_display
            WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
            """
        case .encryption:
            """
            SELECT state || '|' || confirmed_by || '|' || COALESCE(algorithm, '-') || '|' || downgrade FROM room_encryption
            WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
            """
        case .summary:
            """
            SELECT hex(display_name) || '|' || name_source || '|' || COALESCE(avatar_mxc, '-') || '|' || kind || '|' || directness || '|' || encryption
            FROM room_summary WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
            """
        case .meta:
            """
            SELECT own_membership || '|' || state_coverage || '|' || member_coverage FROM room_meta
            WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
