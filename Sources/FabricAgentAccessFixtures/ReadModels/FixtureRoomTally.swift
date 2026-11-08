internal import FabricAgentAccess
internal import FabricCore
package import FabricStore
internal import FabricSync

/// The test-only account-wide read model `fixture_tally` reads (agent access 7.9, 4.10, 6.0): each room of the account's
/// room list that the grant shows, with the room-total unread messages the room list shows for it. It is an
/// `AgentReadable` type, so a tool reaches it only through `AccountReads.read`, and it applies the grant's room filter
/// inside its own read with the resolver's rule (`RoomVisibilityReading.shown(in:under:)`: joined or invited, and not
/// encrypted when the grant leaves encrypted conversations out), so a room the grant hides never reaches an output.
///
/// ```swift
/// let rooms = try await context.account().read(FixtureRoomTally.self).rooms()
/// ```
package struct FixtureRoomTally: AgentReadable {
    /// The account's readers, migrations and the grant's room filter.
    private let scope: AccountReadScope

    /// The tally over `scope`.
    package init(scope: AccountReadScope) {
        self.scope = scope
    }

    /// The rooms the grant shows among the room list's first `PageLimit.maximum` rows, in the list's order, each with
    /// its unread messages (absent until the counts projection wrote the room's row). The list and its counts are one
    /// snapshot and the grant's rule a second one, so a room whose visibility changed between the two is decided by the
    /// later reading.
    package func rooms() async throws(StoreFailure) -> [FixtureTalliedRoom] {
        guard let limit = try? PageLimit(PageLimit.maximum) else {
            return []
        }
        let pages = RoomListPages(reader: RepositoryReader(readers: scope.readers, area: .roomList, migrations: scope.migrations))
        let rows = try await pages.firstPage(limit: limit).value.items
        let filter = scope.rooms
        return try await scope.readers.read { snapshot throws(StoreFailure) -> [FixtureTalliedRoom] in
            var shown: [FixtureTalliedRoom] = []
            for row in rows {
                guard try RoomVisibilityReading.read(row.room, in: snapshot).shown(in: Set(OwnMembership.allCases), under: filter) else {
                    continue
                }
                switch row.unread {
                case .counted(let totals): shown.append(FixtureTalliedRoom(conversation: row.room, unread: totals.unread))
                case .notCounted: shown.append(FixtureTalliedRoom(conversation: row.room, unread: nil))
                }
            }
            return shown
        }.value
    }
}
