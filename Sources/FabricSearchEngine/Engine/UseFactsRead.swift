package import FabricCore
package import FabricStore

extension UseFacts {
    /// The days a conversation's openings count over (R7): opened on at least `openedDaysNeeded` of the last 14 local
    /// days.
    static let openedDaysWindow: Int64 = 14
    /// The distinct local days of the window a conversation must have been opened on (R7).
    static let openedDaysNeeded = 3
    /// How far back a message the person wrote makes its conversation used (R7), and a reply makes its person one of
    /// theirs (R8): 30 days.
    static let recentMs: Int64 = 30 * 86_400_000
    /// One day.
    static let dayMs: Int64 = 86_400_000

    /// The person's use facts at `now` (this Mac's clock, ms since 1970), read in `snapshot`, the account store's read
    /// transaction with the search file attached as `search`, once per first page:
    /// - a conversation is used when the person wrote in it in the last 30 days (`use_conversation.last_sent_ms`) or
    ///   opened it on at least 3 of the last 14 local days, today included (`opened_days`) (R7);
    /// - a person is one of theirs when the person replied to them in the last 30 days (`use_person.last_replied_ms`)
    ///   or the person's own list of direct conversations names them (`direct_entry`, the valid entries of `m.direct`)
    ///   (R8).
    /// Reads only the rows that can qualify: the conversations sent in or opened in the windows (by their columns'
    /// bounds), the people replied to in the window, and the valid direct entries.
    package static func read(me: UserId, at now: Int64, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UseFacts {
        let today = (now + localOffsetMs(now)).quotientRoundingDown(by: dayMs)
        let firstDay = today - (openedDaysWindow - 1)
        let sentSince = now - recentMs
        let openedSince = now - (openedDaysWindow + 1) * dayMs
        var conversations = Set<RoomId>()
        for row in try snapshot.query(UseFactsQuery.conversations, Parameters(sentSince, openedSince)) {
            let days = try OpeningTimes(stored: row.openedDays).times.filter { $0 >= firstDay && $0 <= today }
            if (row.lastSent ?? Int64.min) >= sentSince || Set(days).count >= openedDaysNeeded, let room = try? RoomId(row.id) {
                conversations.insert(room)
            }
        }
        var people = Set<UserId>()
        for id in try snapshot.query(UseFactsPeopleQuery.repliedTo, sentSince) + snapshot.query(UseFactsDirectQuery.valid, NoBindings()) {
            if let user = try? UserId(id), user != me {
                people.insert(user)
            }
        }
        return UseFacts(me: me, usedConversations: conversations, people: people)
    }
}

/// One `search.use_conversation` row `UseFacts.read` weighs.
struct UseFactsConversationRow: SQLRowDecodable, Sendable {
    /// `room_id`.
    let id: String
    /// `last_sent_ms`.
    let lastSent: Int64?
    /// `opened_days`.
    let openedDays: [UInt8]

    /// Decodes `room_id, last_sent_ms, opened_days`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        id = try row.text(0)
        lastSent = try row.optionalInt64(1)
        openedDays = try row.blob(2)
    }
}

/// The conversations the person sent in or opened in the windows (`UseFacts.read`), on the attached search file.
enum UseFactsQuery: StoreQuery {
    /// Sent in since `?1`, or opened since `?2`.
    case conversations

    /// The send bound and the opening bound, ms.
    typealias Bindings = Parameters<Int64, Int64>
    /// A row.
    typealias Row = UseFactsConversationRow

    /// The SQL.
    var sql: StaticString {
        "SELECT room_id, last_sent_ms, opened_days FROM search.use_conversation WHERE last_sent_ms >= ?1 OR last_opened >= ?2"
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The people the person replied to since a bound (`UseFacts.read`), on the attached search file.
enum UseFactsPeopleQuery: StoreQuery {
    /// Replied to since the bound.
    case repliedTo

    /// The bound, ms.
    typealias Bindings = Int64
    /// A user ID's text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT user_id FROM search.use_person WHERE last_replied_ms >= ?" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The people the person's own list of direct conversations names (`m.direct`, its valid entries), in the store.
enum UseFactsDirectQuery: StoreQuery {
    /// The valid entries' users.
    case valid

    /// No parameters.
    typealias Bindings = NoBindings
    /// A user ID's text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT DISTINCT user_key FROM direct_entry WHERE validity = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
