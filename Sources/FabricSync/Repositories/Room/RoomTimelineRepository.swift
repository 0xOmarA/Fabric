package import FabricStore

/// The timeline of one room an agent may read (agent access 6.0; DC 8): the windows the interface's timeline reads,
/// through the same `ReaderPool`, for the room the grant's resolver returned.
///
/// ```swift
/// let timeline = account.room(RoomTimelineRepository.self, in: visible)
/// let read = try await timeline.window(.latest(rows))
/// ```
package struct RoomTimelineRepository: AgentRoomReadable {
    /// The room.
    package let room: VisibleRoom
    /// The account's readers.
    private let windows: ReaderPool

    /// The timeline of `room` over `scope`.
    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.room = room
        windows = scope.readers
    }

    /// The window `request` names, with the store version it reflects.
    package func window(_ request: WindowRequest) async throws(StoreFailure) -> Versioned<TimelineWindowRead> {
        try await windows.timelineWindow(room: room.id, request)
    }
}
