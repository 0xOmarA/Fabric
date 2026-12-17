internal import FabricCore
package import FabricStore

/// Why a hit was kept from the page (review of the sealed file layer, finding 6): the search file is advisory, and
/// what the account store says at the moment a page leaves the reader decides.
package enum WithheldReason: Sendable, Hashable, CaseIterable {
    /// The person never read the conversation: only invited or knocking, or unknown to the store.
    case notReadable
    /// The conversation was forgotten; its history is being deleted.
    case forgotten
    /// The store holds the event in another conversation than the record says.
    case otherConversation
    /// The store holds the event redacted.
    case deleted
    /// The store holds another version of the event's content (an edit, a late decryption).
    case otherVersion
    /// The authoritative event is absent.
    case notKept
    /// The search file found the key but holds no record for it: postings and records of different times.
    case noRecord
}

/// What the account store says of one hit.
package enum HitStanding: Sendable, Hashable {
    /// The hit may be shown, as this says.
    case shown(MessageHitStanding)
    /// The hit must not be shown or returned.
    case withheld(WithheldReason)

    /// Joined, the event held as the record says.
    package static let current = HitStanding.shown(.joined)
}

/// The account store's answer for a page's records, and the point reads it took.
package struct AuthorityAnswer: Sendable, Equatable {
    /// One standing per record, in the records' order.
    package let standings: [HitStanding]
    /// Point reads of the account store.
    package let reads: Int64

    package init(standings: [HitStanding], reads: Int64) {
        self.standings = standings
        self.reads = reads
    }
}

/// The account store as the authority over a page of hits, read in the same moment the page leaves the reader.
package protocol SearchAuthority: ~Copyable {
    /// The standing of each record's message.
    func standing(of records: [SearchRecord]) throws(StoreFailure) -> AuthorityAnswer
}

/// An index hit is only a candidate. Authorize it against current room access,
/// redaction state and the exact effective content version in the same snapshot.
package enum StoreSearchAuthority {
    package static func standing(of records: [SearchRecord], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> AuthorityAnswer {
        var reads: Int64 = 0
        var rooms: [RoomId: RoomVerdict] = [:]
        var standings: [HitStanding] = []
        for record in records {
            switch try access(to: record.room, rooms: &rooms, in: snapshot) {
            case .withheld(let reason):
                standings.append(.withheld(reason))
            case .readable(let conversation):
                let event = try snapshot.query(eventStandingQuery, record.event.rawValue).first
                reads += 1
                standings.append(verdict(of: record, event: event, conversation: conversation))
            }
        }
        return AuthorityAnswer(standings: standings, reads: reads + Int64(rooms.count))
    }

    static func access(to id: RoomId, rooms: inout [RoomId: RoomVerdict], in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> RoomVerdict
    {
        if let cached = rooms[id] { return cached }
        let standing = try snapshot.query(roomStandingQuery, Parameters(id.rawValue, forgetJob, Array(id.rawValue.utf8))).first
        let access = verdict(of: standing)
        rooms[id] = access
        return access
    }

    /// The name of the compaction job whose marks are the rooms waiting to be forgotten (`CompactionJob.name` in
    /// FabricSync, which FabricSearch cannot import).
    static let forgetJob = "compaction"

    /// A conversation's verdict from its row: joined, left, banned and never-joined readable ones are readable (their history is still shown;
    /// "may no longer read" means forgotten only), invited and knocked are not, and one with the compaction job's
    /// forget mark shows nothing while its deletion runs.
    private static func verdict(of room: RoomStanding?) -> RoomVerdict {
        guard let room else {
            return .withheld(.notReadable)
        }
        if room.forgotten {
            return .withheld(.forgotten)
        }
        switch OwnMembership(rawValue: room.membership) {
        case .joined: return .readable(.joined)
        case .left, .banned: return .readable(.left)
        case .outsider: return .readable(.notJoined)
        case .invited, .knocked, nil: return .withheld(.notReadable)
        }
    }

    private static func verdict(of record: SearchRecord, event: EventStanding?, conversation: MessageHitStanding) -> HitStanding {
        guard let event else { return .withheld(.notKept) }
        guard event.room == record.room.rawValue else { return .withheld(.otherConversation) }
        guard event.redaction == RedactionState.none.rawValue else { return .withheld(.deleted) }
        guard event.contentVersion == record.contentVersion else { return .withheld(.otherVersion) }
        return .shown(conversation)
    }
}

enum RoomVerdict {
    case readable(MessageHitStanding)
    case withheld(WithheldReason)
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
/// Once per conversation of every page.
/// Binds the room ID, the compaction job's name, the room ID's bytes (the mark's item).
private let roomStandingQuery: some StoreQuery<Parameters<String, String, [UInt8]>, RoomStanding> = SyncModule.query(
    """
    SELECT m.own_membership, EXISTS (SELECT 1 FROM job_mark WHERE job = ?2 AND item = ?3)
    FROM room_ref AS r JOIN room_meta AS m ON m.room_nid = r.room_nid WHERE r.room_id = ?1
    """
)

/// An event's conversation, redaction and content version, as far as the store still holds them.
struct EventStanding: SQLRowDecodable, Sendable {
    /// The conversation's ID.
    let room: String
    let redaction: Int64
    /// `event_effective.content_version`; nil when gone.
    let contentVersion: [UInt8]?

    /// Decodes `room_id, redaction, content_version`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        redaction = try row.int64(1)
        contentVersion = try row.optionalBlob(2)
    }
}

/// Reads an event's standing by its ID.
/// Once per hit of every page.
/// Binds the event ID.
private let eventStandingQuery: some StoreQuery<String, EventStanding> = SyncModule.query(
    """
    SELECT rr.room_id, e.redaction, f.content_version
    FROM event_ref AS r JOIN room_ref AS rr ON rr.room_nid = r.room_nid
    JOIN event AS e ON e.event_nid = r.event_nid LEFT JOIN event_effective AS f ON f.event_nid = r.event_nid
    WHERE r.event_id = ?
    """
)
