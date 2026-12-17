package import FabricCore
package import FabricStore

extension UseFacts {
    /// Ranking uses recent sends seeded by the history walk and current direct
    /// conversations. The account stores only the last opening of each room.
    package static func read(me: UserId, at now: Int64, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UseFacts {
        let since = now - 30 * 86_400_000
        let rooms = try snapshot.query(recentSends, since).compactMap { try? RoomId($0) }
        let people = try snapshot.query(useFactsDirectQuery, NoBindings()).compactMap { try? UserId($0) }
        return UseFacts(me: me, usedConversations: Set(rooms), people: Set(people).subtracting([me]))
    }
}

private let recentSends: some StoreQuery<Int64, String> = SearchFileModule.query(
    "SELECT room_id FROM search.use_conversation WHERE last_sent_ms >= ?"
)

private let useFactsDirectQuery: some StoreQuery<NoBindings, String> = SyncModule.query(
    "SELECT DISTINCT user_key FROM direct_entry WHERE validity = 1"
)
