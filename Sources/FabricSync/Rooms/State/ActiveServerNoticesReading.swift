package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// The account's active server notices (DC 9.9, 9.11; `server_notices.md`: "Active notices are represented by the
/// pinned events in the server notices room", shown "through special UI and not through the normal pinned events
/// interface"): the pinned `m.server_notice` messages of every joined room whose stored `m.tag` carries
/// `m.server_notice`, rooms in room-ID order and each room's notices in pin order.
///
/// Each room's pins are read by `PinnedEventsReading`, so a notice is classified by the same `PinClassifier` that keeps
/// it out of the normal pinned list: redacted notices, notices of an untagged room and pins that are not notices are
/// never active. Pins the store lacks are listed in `missing`, for the caller to fetch by ID through the event loader,
/// whose remembered outcomes and retry policy decide whether a request goes out.
///
/// The read depends on the room's `pinned_events` state, its `m.tag`, the account's membership, the pinned events
/// (decryption, redaction, edits) and the event loader's outcomes; `interest` names those kinds and `touches` says
/// whether a commit's changes concern it, so an observer reads again exactly then.
///
/// ```swift
/// let subscription = feed.subscribe(ActiveServerNoticesReading.interest)
/// let notices = try ActiveServerNoticesReading(plaintext: DecryptedRelationPlaintext()).read(in: snapshot)
/// banner.show(notices.notices); fetch(notices.missing)
/// ```
package struct ActiveServerNoticesReading: Sendable {
    /// The kinds whose changes can change the active notices.
    package static let interest: Set<InputKind> = [.roomState, .accountData, .membership, .timeline, .decryption, .redactions, .relations]

    /// The pins of each notices room.
    private let pins: PinnedEventsReading

    /// A read whose encrypted notices are read through `plaintext`.
    package init(plaintext: any RelationPlaintextSource) {
        pins = PinnedEventsReading(plaintext: plaintext)
    }

    /// Whether `changes` can change the active notices: any mark of `interest`. A pinned event a fetch stores is marked
    /// at its own scope, and the notices rooms are found by reading, so no narrower test is sound.
    package static func touches(_ changes: DirtySet) -> Bool {
        interest.contains { !changes.scopes(of: $0).isEmpty }
    }

    /// The active notices now.
    package func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActiveServerNotices {
        var rooms: [RoomId] = []
        for row in try snapshot.query(JoinedTaggedRoomsQuery.all, NoBindings()) {
            let content = try? TagContent(json: JSONDocument.parse(row.content).root)
            guard ServerNoticeRule.marksNoticeRoom(content), case .interned(let room) = try snapshot.identifier(of: row.room) else {
                continue
            }
            rooms.append(room)
        }
        var notices: [ActiveServerNotice] = []
        var missing: [PinnedEventReference] = []
        for room in rooms.sorted(by: { $0.rawValue < $1.rawValue }) {
            let roomPins = try pins.pins(of: room, in: snapshot)
            notices += roomPins.activeNotices
            missing += roomPins.unknown.map { PinnedEventReference(room: room, event: $0) }
        }
        return ActiveServerNotices(notices: notices, missing: missing)
    }
}

/// The active server notices at one snapshot.
package struct ActiveServerNotices: Sendable, Equatable {
    /// The notices, by room and then pin order.
    package let notices: [ActiveServerNotice]
    /// The notices rooms' pins the store lacks, which may be notices once fetched.
    package let missing: [PinnedEventReference]

    /// None.
    package static let none = ActiveServerNotices(notices: [], missing: [])
}

/// A pinned event of a room.
package struct PinnedEventReference: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// The pinned event.
    package let event: EventId

    /// The pin of `event` in `room`.
    package init(room: RoomId, event: EventId) {
        self.room = room
        self.event = event
    }
}

/// One joined room's stored `m.tag` content.
struct TaggedRoomRow: SQLRowDecodable, Sendable {
    /// The room.
    let room: RoomNid
    /// The content bytes.
    let content: [UInt8]

    /// Decodes `room_nid, content`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try RoomNid(row: row)
        content = try row.blob(1)
    }
}

/// Every joined room's `m.tag` document, for the rooms tagged `m.server_notice`.
enum JoinedTaggedRoomsQuery: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One room's tags.
    typealias Row = TaggedRoomRow

    /// The SQL: the rooms with room account data of type `m.tag` whose own membership is joined.
    var sql: StaticString {
        """
        SELECT a.room_nid, a.content FROM account_data AS a JOIN room_meta AS m ON m.room_nid = a.room_nid
        WHERE a.scope = 2 AND a.type = 'm.tag' AND m.own_membership = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
