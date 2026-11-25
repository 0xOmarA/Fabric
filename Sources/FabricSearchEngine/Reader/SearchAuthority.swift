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
    /// The store no longer holds the event and keeps no version of it, or another one (`search_kept`): it does not
    /// vouch for the record.
    case notKept
    /// The search file found the key but holds no record for it: postings and records of different times.
    case noRecord
}

/// The person's relation to a shown hit's conversation.
package enum HitConversation: Sendable, Hashable {
    /// Joined.
    case joined
    /// Left, removed or banned: still findable up to the leave, as its history is still shown, and the result says so
    /// (the lead's decision of 2026-11-17).
    case left
    /// Never joined: a public conversation anyone may read, stored so search covers it; the result says so.
    case notJoined
}

/// Whether the store still holds a shown hit's event.
package enum HitEvent: Sendable, Hashable {
    /// The store holds it as the record says.
    case held
    /// Eviction deleted it; the search record is the only copy of its text, and the card is drawn from the record.
    case evicted
}

/// What the store says of a hit it lets through.
package struct ShownHit: Sendable, Hashable {
    /// The conversation's standing.
    package let conversation: HitConversation
    /// The event's standing.
    package let event: HitEvent

    /// A standing from its parts.
    package init(conversation: HitConversation, event: HitEvent) {
        self.conversation = conversation
        self.event = event
    }
}

/// What the account store says of one hit.
package enum HitStanding: Sendable, Hashable {
    /// The hit may be shown, as this says.
    case shown(ShownHit)
    /// The hit must not be shown or returned.
    case withheld(WithheldReason)

    /// Joined, the event held as the record says.
    package static let current = HitStanding.shown(ShownHit(conversation: .joined, event: .held))
    /// Joined, the event evicted, and the store keeps the record's version.
    package static let evicted = HitStanding.shown(ShownHit(conversation: .joined, event: .evicted))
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
package protocol SearchAuthority: ~Copyable {
    /// The standing of each record's message.
    func standing(of records: [SearchRecord]) throws(StoreFailure) -> AuthorityAnswer
}

/// The account store's reads behind `SearchAuthority` (DC 3.6 "search_kept"): one read per conversation of the page
/// (its own membership and whether it waits to be forgotten), one per hit (the event's conversation, redaction and
/// content version), and, for a hit whose event row is gone, one of the store's kept word on it (`search_kept`): shown
/// only when that row is `current`, in the record's conversation, at the record's version. At most two reads a hit,
/// about sixty a page of thirty.
package enum StoreSearchAuthority {
    /// The standings of `records` in `snapshot`.
    package static func standing(of records: [SearchRecord], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> AuthorityAnswer {
        var reads: Int64 = 0
        var rooms: [RoomId: RoomVerdict] = [:]
        var standings: [HitStanding] = []
        for record in records {
            let room: RoomVerdict
            if let known = rooms[record.room] {
                room = known
            } else {
                let found = try snapshot.query(RoomStandingQuery.byID, Parameters(record.room.rawValue, forgetJob, Array(record.room.rawValue.utf8))).first
                reads += 1
                room = Self.verdict(of: found)
                rooms[record.room] = room
            }
            guard case .readable(let conversation) = room else {
                if case .withheld(let reason) = room {
                    standings.append(.withheld(reason))
                }
                continue
            }
            let event = try snapshot.query(EventStandingQuery.byID, record.event.rawValue).first
            reads += 1
            switch Self.verdict(of: record, event: event) {
            case .success(.held):
                standings.append(.shown(ShownHit(conversation: conversation, event: .held)))
            case .success(.evicted):
                let kept = try snapshot.query(KeptStandingQuery.byKey, SearchModule.keptKey(of: record.event)).first
                reads += 1
                standings.append(Self.vouches(kept, for: record) ? .shown(ShownHit(conversation: conversation, event: .evicted)) : .withheld(.notKept))
            case .failure(let refusal):
                standings.append(.withheld(refusal.reason))
            }
        }
        return AuthorityAnswer(standings: standings, reads: reads)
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

    /// Whether the store's kept word on an event whose row is gone vouches for `record`: `current`, in the record's
    /// conversation, at its version.
    private static func vouches(_ kept: KeptStanding?, for record: SearchRecord) -> Bool {
        guard let kept else {
            return false
        }
        return kept.state == SearchKeptState.current.rawValue && kept.room == record.room.rawValue
            && kept.contentVersion == SearchModule.keptVersion(record.contentVersion)
    }

    /// A hit's event verdict from its row.
    private static func verdict(of record: SearchRecord, event: EventStanding?) -> Result<HitEvent, Refusal> {
        guard let event else {
            return .success(.evicted)
        }
        guard event.room == record.room.rawValue else {
            return .failure(Refusal(reason: .otherConversation))
        }
        guard let redaction = event.redaction else {
            return .success(.evicted)
        }
        if redaction == RedactionState.redacted.rawValue {
            return .failure(Refusal(reason: .deleted))
        }
        return event.contentVersion == record.contentVersion ? .success(.held) : .failure(Refusal(reason: .otherVersion))
    }
}

/// What the store says of a conversation.
private enum RoomVerdict {
    /// Its messages may be shown, with the person's relation to it.
    case readable(HitConversation)
    /// None of its messages may be shown.
    case withheld(WithheldReason)
}

/// Why an event's hit is refused.
private struct Refusal: Error {
    /// The reason.
    let reason: WithheldReason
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

/// The store's kept word on an event whose row is gone.
struct KeptStanding: SQLRowDecodable, Sendable {
    /// The version search may show (first 16 bytes).
    let contentVersion: [UInt8]
    /// `SearchKeptState`.
    let state: Int64
    /// The conversation's ID.
    let room: String

    /// Decodes `content_version, state, room_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        contentVersion = try row.blob(0)
        state = try row.int64(1)
        room = try row.text(2)
    }
}

/// Reads the kept word on an event by its key (`SearchModule.keptKey`).
enum KeptStandingQuery: StoreQuery {
    /// By key.
    case byKey

    /// The key.
    typealias Bindings = [UInt8]
    /// The kept word.
    typealias Row = KeptStanding

    /// The SQL.
    var sql: StaticString {
        """
        SELECT k.content_version, k.state, r.room_id FROM search_kept AS k JOIN room_ref AS r ON r.room_nid = k.room_nid
        WHERE k.event_key = ?
        """
    }
    /// The search module's table.
    var module: SchemaModuleID { .search }
    /// Once per evicted hit of every page.
    var heat: StatementHeat { .hot }
}
