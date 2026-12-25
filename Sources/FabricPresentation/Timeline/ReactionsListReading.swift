package import FabricCore
package import FabricStore
internal import FabricSync
internal import os

/// Everyone who reacted to a message (owner report R3 of 2026-11-17; DESIGN.md C66's reactions list): for each reaction
/// key, every person who reacted with it, the earliest first, each named as the room names them, the account included.
/// Groups come in the order their keys first appeared, as the pills do. The same rows the pill counts fold (valid
/// annotations in the target's home), without ignored senders, so the list and the pill never disagree on who counts.
///
/// It reads once, when the list opens, in one snapshot off the main actor; it asks the server for nothing.
///
/// ```swift
/// let reading = ReactionsListReading(room: room, account: me, readers: surface.readers)
/// if case .groups(let groups) = await reading.reactions(of: event) { list.show(groups) }
/// ```
nonisolated package struct ReactionsListReading: Sendable {
    let room: RoomId
    /// The account's own user, said as "You" by the list.
    let account: UserId
    /// The store's readers.
    let readers: any SnapshotReading

    /// A reader of `room`'s reactions for `account`, through `readers`.
    package init(room: RoomId, account: UserId, readers: any SnapshotReading) {
        self.room = room
        self.account = account
        self.readers = readers
    }

    /// Everyone who reacted to `event`; `.unknown` when the store does not hold the event or the read failed.
    @concurrent package func reactions(of event: EventId) async -> ReactionsList {
        let room = room
        let account = account
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> ReactionsList in
                guard case .interned(let reference) = try snapshot.lookup(event) else {
                    return .unknown
                }
                let current = try RelationsRead.reactions(on: reference.nid, in: snapshot)
                let confirmed = Set(current.compactMap { group -> String? in
                    if case .confirmed = group.own { return group.groupKey }
                    return nil
                })
                var groups: [ReactionListGroup] = []
                var places: [String: Int] = [:]
                var seen: Set<String> = []
                for row in try snapshot.query(everyReactorQuery, reference.nid.value) {
                    if row.sender == account, !confirmed.contains(row.groupingKey) { continue }
                    guard seen.insert(row.groupingKey + "\u{0}" + row.sender.rawValue).inserted else {
                        continue
                    }
                    let label: SenderLabel =
                        switch try RoomSummaryRead.memberName(of: row.sender, in: room, snapshot: snapshot) {
                        case .named(let name): .named(name)
                        case .notNamed: .userId(row.sender)
                        }
                    let person = ReactionListPerson(
                        user: row.sender, label: label, isAccount: row.sender == account, time: ServerInstant(milliseconds: row.timestamp),
                        avatar: try RoomSummaryRead.memberAvatar(of: row.sender, in: room, snapshot: snapshot))
                    if let place = places[row.groupingKey] {
                        groups[place].people.append(person)
                    } else {
                        places[row.groupingKey] = groups.count
                        groups.append(ReactionListGroup(key: row.key, people: [person]))
                    }
                }
                // Until sync supplies a timestamp, name the account without inventing one.
                for reaction in current {
                    guard case .outgoing = reaction.own else { continue }
                    let person = ReactionListPerson(
                        user: account, label: .userId(account), isAccount: true, time: nil,
                        avatar: try RoomSummaryRead.memberAvatar(of: account, in: room, snapshot: snapshot))
                    if let place = places[reaction.groupKey] {
                        groups[place].people.append(person)
                    } else {
                        groups.append(ReactionListGroup(key: reaction.key, people: [person]))
                    }
                }
                return .groups(groups)
            }.value
        } catch {
            Log.ui.error("the reactions of a message could not be read: \(cases: error)")
            return .unknown
        }
    }
}

/// Everyone who reacted to a message, as the reactions list shows them.
nonisolated package enum ReactionsList: Sendable, Equatable {
    /// The store cannot say: the message is not stored, or the read failed.
    case unknown
    /// The groups, in the order their keys first appeared.
    case groups([ReactionListGroup])
}

/// One reaction key with everyone who reacted with it.
nonisolated package struct ReactionListGroup: Sendable, Equatable {
    /// The key as its first annotation sent it, as the pill shows it.
    package let key: String
    /// The people, the earliest first, each once.
    package var people: [ReactionListPerson]

    /// A group of `key` with `people`.
    package init(key: String, people: [ReactionListPerson]) {
        self.key = key
        self.people = people
    }
}

/// One person who reacted with one key.
nonisolated package struct ReactionListPerson: Sendable, Equatable {
    package let user: UserId
    /// Their name in the room, or their user ID while none is known.
    package let label: SenderLabel
    /// Whether it is the account, which the list says as "You".
    package let isAccount: Bool
    /// When they reacted (`origin_server_ts` of their earliest annotation with the key).
    package let time: ServerInstant?
    /// Their picture in the room.
    package let avatar: MxcUri?

    /// A person of a group.
    package init(user: UserId, label: SenderLabel, isAccount: Bool, time: ServerInstant?, avatar: MxcUri? = nil) {
        self.user = user
        self.label = label
        self.isAccount = isAccount
        self.time = time
        self.avatar = avatar
    }
}

/// Every counted annotation of a target with its sender and time: the rows the reaction count folds (valid, in the
/// target's home, the subquery `ReactorsQuery` uses), without ignored senders, in the order they were stored.
/// Runs when a reactions list opens.
/// The annotations of one target.
/// Binds the target's event integer.
/// Seeks `event_relation_target`.
nonisolated private let everyReactorQuery: some StoreQuery<Int64, EveryReactorRow> = SyncModule.query(
    """
    SELECT r.key_norm, r.key, ur.user_id, e.origin_ts
      FROM event_relation AS r
      JOIN user_ref AS ur ON ur.user_nid = r.sender_nid
      JOIN event AS e ON e.event_nid = r.relating_nid
      WHERE r.target_nid = ?1 AND r.rel_type = 2 AND r.validity = 1
        AND r.room_nid = (
          SELECT coalesce(he.room_nid, hf.room_nid) FROM event_ref AS hf LEFT JOIN event AS he ON he.event_nid = hf.event_nid
          WHERE hf.event_nid = ?1)
        AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = r.sender_nid)
      ORDER BY r.relating_nid
    """
)

/// One counted annotation.
nonisolated struct EveryReactorRow: SQLRowDecodable, Sendable {
    let groupingKey: String
    /// The key as sent.
    let key: String
    let sender: UserId
    /// `origin_server_ts`.
    let timestamp: Int64

    /// Decodes `key_norm, key, user_id, origin_ts`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        groupingKey = try row.text(0)
        key = try row.text(1)
        guard let sender = try? UserId(try row.text(2)) else {
            throw row.failure(2, .outOfRange)
        }
        self.sender = sender
        timestamp = try row.int64(3)
    }
}
