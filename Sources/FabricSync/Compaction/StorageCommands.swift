package import FabricCore
internal import FabricE2EE
internal import FabricStore
package import FabricWork
internal import os

/// Older installations queued this separately. Finish those commands without touching the marker.
package struct RoomOpenedCommand: CommandPayload, SingleRoomPayload {
    /// `sync.roomOpened`.
    package static let kind = CommandKindID("sync.roomOpened")

    package let room: RoomId

    package init(room: RoomId) {
        self.room = room
    }
}

/// Imports `RoomOpenedCommand`: records the opening at the homeserver's time, never moving it back. Before the first
/// response told the time, nothing is recorded (the room then counts as not opened, and it is opened again soon).
struct RoomOpenedHandler: CommandHandler {
    typealias Payload = RoomOpenedCommand
    let clock: any HomeserverClock

    func handle(_ command: ImportedCommand<RoomOpenedCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try record(command.payload.room, in: &txn)
    }

    func record(_ id: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .known(let now) = clock.now() else {
            Log.sync.notice("room opening not recorded: the homeserver's time is not known yet")
            return
        }
        let room = try txn.intern(id)
        try txn.execute(roomOpenedWrite, Parameters(room, now.milliseconds), effect: .bookkeeping)
    }
}

/// Records a room's newest opening.
/// Inserts the row or moves it forward.
/// Binds the room and the opening time in homeserver milliseconds.
private let roomOpenedWrite: some StoreStatement<Parameters<RoomNid, Int64>> = SyncModule.statement(
    """
    INSERT INTO room_opened (room_nid, opened_ms) VALUES (?1, ?2)
    ON CONFLICT (room_nid) DO UPDATE SET opened_ms = max(opened_ms, excluded.opened_ms)
    """
)
