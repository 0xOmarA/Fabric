package import FabricCore
package import FabricStore

/// The summary of one room an agent may read (agent access 6.0; DC 9.2): the record the sidebar row and the room
/// header read (name, avatar, latest item, unread counts) and its members' disambiguated names, for the room the
/// grant's resolver returned.
///
/// ```swift
/// let summary = account.room(RoomSummaryRepository.self, in: visible)
/// if case .summarised(let record) = try await summary.summary() { ... }
/// ```
package struct RoomSummaryRepository: AgentRoomReadable {
    /// The room.
    package let room: VisibleRoom
    /// The account's readers.
    private let readers: ReaderPool

    /// The summary of `room` over `scope`'s readers.
    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.room = room
        readers = scope.readers
    }

    /// The room's summary record.
    package func summary() async throws(StoreFailure) -> RoomSummaryLookup {
        let room = room.id
        return try await readers.read { snapshot throws(StoreFailure) in try RoomSummaryRead.summary(of: room, in: snapshot) }.value
    }

    /// The name the room shows for `user`.
    package func memberName(of user: UserId) async throws(StoreFailure) -> MemberNameLookup {
        let room = room.id
        return try await readers.read { snapshot throws(StoreFailure) in try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) }.value
    }
}
