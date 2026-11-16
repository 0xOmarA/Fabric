internal import FabricCore
package import FabricStore

/// Why a hit was kept from the page (review of the sealed file layer, finding 6): the search file is advisory, and
/// what the account store says at the moment a page leaves the reader decides.
package enum WithheldReason: Sendable, Hashable, CaseIterable {
    /// The conversation is not joined (left, banned, invited, knocked, or unknown to the store).
    case notJoined
    /// The conversation was forgotten; its history is being deleted.
    case forgotten
    /// The store holds the event in another conversation than the record says.
    case otherConversation
    /// The store holds the event redacted.
    case deleted
    /// The store holds another version of the event's content (an edit, a late decryption).
    case otherVersion
    /// The search file found the key but holds no record for it: postings and records of different times.
    case noRecord
}

/// What the account store says of one hit.
package enum HitStanding: Sendable, Hashable {
    /// The store holds the event as the record says, in a joined conversation.
    case current
    /// The store no longer holds the event (eviction keeps the search record by design), the conversation is joined
    /// and not forgotten, and the store knows of no change since.
    case evicted
    /// The hit must not be shown or returned.
    case withheld(WithheldReason)

    /// Whether the hit may be shown.
    package var shown: Bool {
        if case .withheld = self { false } else { true }
    }
}

/// The account store's answer for a page's records, and the point reads it took.
package struct AuthorityAnswer: Sendable, Equatable {
    /// One standing per record, in the records' order.
    package let standings: [HitStanding]
    /// Point reads of the account store.
    package let reads: Int64

    /// An answer from its parts.
    package init(standings: [HitStanding], reads: Int64) {
        self.standings = standings
        self.reads = reads
    }
}

/// The account store as the authority over a page of hits, read in the same moment the page leaves the reader.
package protocol SearchAuthority {
    /// The standing of each record's message.
    func standing(of records: [SearchRecord]) throws(StoreFailure) -> AuthorityAnswer
}

/// The account store's reads behind `SearchAuthority`: one read per conversation of the page (its own membership
/// and whether it waits to be forgotten) and one per hit (the event's conversation, redaction and content version),
/// about thirty a page.
///
/// What it cannot see yet: a change to a message the store no longer holds. Eviction deletes the event row and,
/// once nothing names it, the redaction that deleted it, so an old record of a message redacted or edited after
/// (or before) its eviction reads as `evicted` here. Closing that needs a store table this branch does not own
/// (the hand-in names it).
package enum StoreSearchAuthority {
    /// The standings of `records` in `snapshot`.
    package static func standing(of records: [SearchRecord], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> AuthorityAnswer {
        var reads: Int64 = 0
        var rooms: [RoomId: HitStanding] = [:]
        var standings: [HitStanding] = []
        for record in records {
            let room: HitStanding
            if let known = rooms[record.room] {
                room = known
            } else {
                let found = try snapshot.query(RoomStandingQuery.byID, Parameters(record.room.rawValue, forgetJob, Array(record.room.rawValue.utf8))).first
                reads += 1
                room = Self.standing(of: found)
                rooms[record.room] = room
            }
            guard room.shown else {
                standings.append(room)
                continue
            }
            let event = try snapshot.query(EventStandingQuery.byID, record.event.rawValue).first
            reads += 1
            standings.append(Self.standing(of: record, event: event))
        }
        return AuthorityAnswer(standings: standings, reads: reads)
    }

    /// The name of the compaction job whose marks are the rooms waiting to be forgotten (`CompactionJob.name` in
    /// FabricSync, which FabricSearch cannot import).
    static let forgetJob = "compaction"

    /// A conversation's standing from its row.
    private static func standing(of room: RoomStanding?) -> HitStanding {
        guard let room, room.membership == OwnMembership.joined.rawValue else {
            return .withheld(.notJoined)
        }
        return room.forgotten ? .withheld(.forgotten) : .current
    }

    /// A hit's standing from its event's row.
    private static func standing(of record: SearchRecord, event: EventStanding?) -> HitStanding {
        guard let event else {
            return .evicted
        }
        guard event.room == record.room.rawValue else {
            return .withheld(.otherConversation)
        }
        guard let redaction = event.redaction else {
            return .evicted
        }
        if redaction == RedactionState.redacted.rawValue {
            return .withheld(.deleted)
        }
        return event.contentVersion == record.contentVersion ? .current : .withheld(.otherVersion)
    }
}

/// A conversation's own membership and whether it waits to be forgotten.
struct RoomStanding: SQLRowDecodable, Sendable {
    /// `room_meta.own_membership`.
    let membership: Int64
    /// Whether the compaction job holds a forget mark for it.
    let forgotten: Bool

    /// Decodes `own_membership, forgotten`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        membership = try row.int64(0)
        forgotten = try row.int64(1) != 0
    }
}

/// Reads a conversation's standing by its ID.
enum RoomStandingQuery: StoreQuery {
    /// By room ID.
    case byID

    /// The room ID, the compaction job's name, the room ID's bytes (the mark's item).
    typealias Bindings = Parameters<String, String, [UInt8]>
    /// The standing.
    typealias Row = RoomStanding

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.own_membership, EXISTS (SELECT 1 FROM job_mark WHERE job = ?2 AND item = ?3)
        FROM room_ref AS r JOIN room_meta AS m ON m.room_nid = r.room_nid WHERE r.room_id = ?1
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per conversation of every page.
    var heat: StatementHeat { .hot }
}

/// An event's conversation, redaction and content version, as far as the store still holds them.
struct EventStanding: SQLRowDecodable, Sendable {
    /// The conversation's ID.
    let room: String
    /// `event.redaction`; nil when the event row is gone (evicted, its reference kept).
    let redaction: Int64?
    /// `event_effective.content_version`; nil when gone.
    let contentVersion: [UInt8]?

    /// Decodes `room_id, redaction, content_version`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        redaction = try row.optionalInt64(1)
        contentVersion = try row.optionalBlob(2)
    }
}

/// Reads an event's standing by its ID.
enum EventStandingQuery: StoreQuery {
    /// By event ID.
    case byID

    /// The event ID.
    typealias Bindings = String
    /// The standing.
    typealias Row = EventStanding

    /// The SQL.
    var sql: StaticString {
        """
        SELECT rr.room_id, e.redaction, f.content_version
        FROM event_ref AS r JOIN room_ref AS rr ON rr.room_nid = r.room_nid
        LEFT JOIN event AS e ON e.event_nid = r.event_nid LEFT JOIN event_effective AS f ON f.event_nid = r.event_nid
        WHERE r.event_id = ?
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per hit of every page.
    var heat: StatementHeat { .hot }
}
