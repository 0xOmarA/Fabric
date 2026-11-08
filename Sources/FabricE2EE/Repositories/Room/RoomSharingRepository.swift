package import FabricStore

/// The key-sharing settings of one room an agent may read (agent access 6.0; EI 1.17): the account's choice of whom
/// this device shares room keys with and the room's own override, as Room Settings › Security reads them, for the room
/// the grant's resolver returned.
///
/// ```swift
/// let sharing = account.room(RoomSharingRepository.self, in: visible)
/// let applied = try await sharing.settings().effective
/// ```
package struct RoomSharingRepository: AgentRoomReadable {
    /// The room.
    package let room: VisibleRoom
    /// The account's readers.
    private let readers: ReaderPool

    /// The sharing settings of `room` over `scope`'s readers.
    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.room = room
        readers = scope.readers
    }

    /// The account's choice and the room's override, as stored.
    package func settings() async throws(StoreFailure) -> SharingPolicySettings {
        let room = room.id
        return try await readers.read { snapshot throws(StoreFailure) in try SharingPolicyStore.settings(of: room, in: snapshot) }.value
    }
}
