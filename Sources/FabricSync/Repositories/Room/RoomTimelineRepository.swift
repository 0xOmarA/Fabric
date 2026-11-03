package import FabricStore

/// The timeline of one room an agent may read (agent access 6.0; DC 8): the windows the interface's timeline reads,
/// through the same `TimelineWindows`, for the room the grant's resolver returned.
///
/// ```swift
/// let timeline = account.room(RoomTimelineRepository.self, in: visible)
/// let read = try await timeline.window(.latest(rows))
/// ```
package struct RoomTimelineRepository: AgentRoomReadable {
    /// The room.
    package let room: VisibleRoom
    /// The windows, over the scope's readers and data migrations.
    private let windows: TimelineWindows

    /// The timeline of `room` over `scope`.
    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.room = room
        windows = TimelineWindows(reader: RepositoryReader(readers: scope.readers, area: .timeline, migrations: scope.migrations))
    }

    /// The window `request` names, with the store version it reflects and the timeline's migration state.
    package func window(_ request: WindowRequest) async throws(StoreFailure) -> RepositoryRead<TimelineWindowRead> {
        try await windows.window(room: room.id, request)
    }
}
