package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The user's "Repair room" (DC 6.9 anomaly `userRequested`): imported as one `sync.repairRoom` intent with the
/// command's ID, unless a repair of the room is already live, which then serves the request. A manual repair
/// runs even where automatic repair stopped after two unsuccessful repairs.
///
/// ```swift
/// _ = try await submitter.submit(try Command(RepairRoomCommand(room: room), lane: .independent, origin: .ui))
/// ```
package struct RepairRoomCommand: CommandPayload {
    /// `sync.repairRoom`.
    package static let kind = CommandKindID("sync.repairRoom")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room to repair.
    package let room: RoomId

    /// A repair request for `room`.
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

/// Imports `RepairRoomCommand`: the room becomes `degraded(userRequested)` unless a repair is running, and the
/// repair is queued with the command's identity.
///
/// ```swift
/// try handlers.register(RepairRoomCommandHandler(anomalies: RoomAnomalies(kinds: kinds)))
/// ```
package struct RepairRoomCommandHandler: CommandHandler {
    /// The command.
    package typealias Payload = RepairRoomCommand

    /// Records the request and queues the repair.
    private let anomalies: RoomAnomalies

    /// A handler queuing repairs through `anomalies`.
    package init(anomalies: RoomAnomalies) {
        self.anomalies = anomalies
    }

    /// Marks the room and queues its repair under the command's ID.
    package func handle(_ command: ImportedCommand<RepairRoomCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let room = command.payload.room
        switch try RoomHealthStore.health(of: room, in: txn) {
        case .repairing:
            return
        case .healthy, .degraded:
            try RoomHealthStore.markDegraded(room, reason: .userRequested, repairs: 0, in: &txn)
        }
        _ = try anomalies.enqueueRepair(
            of: room, reason: .userRequested, id: IntentID(command.context.id), source: .command(command.context.origin),
            trace: command.context.trace, in: &txn)
    }
}
