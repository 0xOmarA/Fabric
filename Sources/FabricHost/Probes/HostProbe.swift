internal import FabricCore
internal import FabricJSON

/// One probe a `probe` line names.
enum HostProbe: Sendable {
    /// The stream position.
    case position
    /// The ownership row.
    case ownership
    /// A room's main sequence.
    case timeline(RoomId)
    /// The live intents.
    case intents
    /// A room's send queue.
    case outgoing(RoomId)
    /// The import tombstones.
    case imported
    /// The inbound Megolm sessions.
    case megolmSessions
    /// A room's members, coverage and health.
    case room(RoomId)
    /// The bootstrap plan.
    case bootstrapPlan

    /// The probe of a `probe` line's arguments: `{"probe": name, "room": id}`.
    init(arguments: JSONView) throws(ControlFailure) {
        let name: String
        do {
            name = try arguments.decode(String.self, at: "probe")
        } catch {
            throw .badRequest("probe needs a probe name")
        }
        switch name {
        case "position": self = .position
        case "ownership": self = .ownership
        case "timeline": self = .timeline(try Self.room(arguments))
        case "intents": self = .intents
        case "outgoing": self = .outgoing(try Self.room(arguments))
        case "imported": self = .imported
        case "megolmSessions": self = .megolmSessions
        case "room": self = .room(try Self.room(arguments))
        case "bootstrapPlan": self = .bootstrapPlan
        default: throw .badRequest("unknown probe \(name)")
        }
    }

    /// The room argument.
    private static func room(_ arguments: JSONView) throws(ControlFailure) -> RoomId {
        do {
            return try arguments.decode(RoomId.self, at: "room")
        } catch {
            throw .badRequest("the probe needs a room")
        }
    }
}
