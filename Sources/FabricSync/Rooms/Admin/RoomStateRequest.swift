package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The window's request for a joined room's complete state (DC 9.1, `sync.refreshRoomState`): a room loaded with only
/// the skeleton's state types holds none of its `m.room.image_pack` events, so the sticker picker and the `:` results
/// would say a room has no packs when it has some (`ImagePackSet.incompleteRooms`). The picker asks for each such room
/// once it opens; the owner's import queues the refresh unless the store already holds the room's full state, the user
/// is not joined, or a refresh is live (its idempotency key `refresh:<room>` joins a request to the one running), so
/// asking again while the picker waits sends nothing more.
///
/// JSON form `{"room"}`.
///
/// ```swift
/// _ = try await commands.submit(try Command(RoomStateRequest(room: room), lane: .independent, origin: .ui))
/// ```
package struct RoomStateRequest: CommandPayload {
    /// `sync.requestRoomState`.
    package static let kind = CommandKindID("sync.requestRoomState")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room whose state is wanted.
    package let room: RoomId

    /// A request for `room`'s complete state.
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

/// Imports `RoomStateRequest`: queues `sync.refreshRoomState` for a joined room whose stored state is not complete;
/// a room the store does not hold, one the user left, and one whose state is complete need nothing.
///
/// ```swift
/// try handlers.register(RoomStateRequestHandler(creator: IntentCreator(kinds: kinds)))
/// ```
package struct RoomStateRequestHandler: CommandHandler {
    /// The command it handles.
    package typealias Payload = RoomStateRequest

    /// Inserts the refresh.
    private let creator: IntentCreator

    /// A handler queueing through `creator`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Queues the refresh of a joined room whose state is not complete.
    package func handle(_ command: ImportedCommand<RoomStateRequest>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try Self.queue(command.payload.room, creator: creator, trace: command.context.trace, in: &txn)
    }

    /// The refresh of `room` this request queues, or the live one it joins: nil for a room the store does not hold, one
    /// the user is not joined to, and one whose state is complete.
    package static func queue(_ room: RoomId, creator: IntentCreator, trace: TraceID, in txn: inout WriteTransaction) throws(StoreFailure)
        -> IntentID?
    {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn),
            meta.ownMembership == .joined
        else {
            return nil
        }
        if case .full = meta.stateCoverage {
            return nil
        }
        return try RefreshRoomStateKind.enqueue(room, creator: creator, trace: trace, in: &txn)
    }
}
