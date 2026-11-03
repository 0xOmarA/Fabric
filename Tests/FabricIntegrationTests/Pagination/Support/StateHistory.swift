import CryptoKit
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import Foundation

/// The digest of a room's live state that back-pagination must leave alone (DC 7.4, C23): the state map and every row
/// derived from current state, and the paging of a room's history to its start.
extension RoomHistoryScenario {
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
