package import FabricCore
package import FabricJSON
internal import FabricStore
package import FabricWork
internal import os

/// Remove from List (DC 10.5; DESIGN 3.30): the user drops a room the list holds after a removal or a ban, where
/// Forget is not offered (a guest, or a server whose `m.forget_forced_upon_leave` already forgot the room). It sends
/// no request: the owner imports it in one transaction that ends the hold and schedules the room's history for the
/// forgotten-room compaction (`HeldRooms.drop(_:in:)`), so the room stays gone after a relaunch. W14.3's
/// `RoomActions.removeFromList(room, consent:)` submits it after the user confirmed (backbone 5.4).
///
/// ```swift
/// _ = try await submitter.submit(try Command(RemoveHeldRoomCommand(room: room), lane: .independent, origin: .ui))
/// ```
package struct RemoveHeldRoomCommand: CommandPayload {
    /// `sync.removeHeldRoom`.
    package static let kind = CommandKindID("sync.removeHeldRoom")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The held room.
    package let room: RoomId

    /// A command removing `room` from the list.
    package init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{room}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{room}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

/// The handler of the held-room command, registered by the runtime with the other commands the owner imports.
///
/// ```swift
/// try HeldRoomImport().register(into: &handlers)
/// ```
package struct HeldRoomImport: Sendable {
    /// The import.
    package init() {}

    /// Registers the handler.
    package func register(into registry: inout CommandHandlerRegistry) throws(CommandRegistrationError) {
        try registry.register(RemoveHeldRoomHandler())
    }
}

/// Imports `RemoveHeldRoomCommand`: drops the held room; a room no longer held (joined again, forgotten, or removed
/// by an earlier command) is left as it is.
struct RemoveHeldRoomHandler: CommandHandler {
    /// The payload.
    typealias Payload = RemoveHeldRoomCommand

    /// Drops the room.
    func handle(_ command: ImportedCommand<RemoveHeldRoomCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        if case .notHeld = try HeldRooms.drop(command.payload.room, in: &txn) {
            Log.sync.notice("remove from list: the room is no longer held; nothing changed")
        }
    }
}
