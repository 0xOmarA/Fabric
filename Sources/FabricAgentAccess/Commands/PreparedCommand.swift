internal import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// A command a body prepared and the framework has not yet checked or submitted (agent access 5.4, 6.0): the
/// engine's own payload with its kind, version, lane, and class, all taken from the kind's
/// registration. It carries no identity and no origin: the gateway gives it both, after its checks.
package struct PreparedCommand: Sendable, Equatable {
    package let kind: CommandKindID
    /// The payload's current version.
    package let payloadVersion: PayloadVersion
    /// The import lane: the room's for a room effect, so an agent's send never reorders the user's.
    package let lane: Lane
    package let payload: JSONValue
    /// The class the payload value declares (4.2 rule 1).
    package let actionClass: PayloadActionClass
    /// What other people would see of it (`OthersSee.effects(of:)`); `nil` for a kind that table does not list.
    package let othersSee: Set<VisibleEffect>?

    package init<Payload: RegisteredCommandPayload>(_ payload: Payload, in room: VisibleRoom?) throws(ToolError) {
        do {
            payloadVersion = try PayloadVersionRange(Payload.payloadVersions).current
        } catch {
            throw .internalFault(FaultReference.logged("a registered kind declares no usable payload version"))
        }
        kind = Payload.kind
        lane = room.map { .serial(.room($0.id)) } ?? .independent
        self.payload = payload.jsonValue()
        actionClass = payload.actionClass
        othersSee = OthersSee.effects(of: payload)
    }

    /// The conversation the command acts in: its room lane's room.
    var room: RoomId? {
        guard case .serial(.room(let room)) = lane else {
            return nil
        }
        return room
    }
}
