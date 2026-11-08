internal import FabricAPI
internal import FabricE2EE
package import FabricCore
internal import FabricJSON

/// A room's `m.room.guest_access` as its server answers a direct state read (`GET /rooms/{roomId}/state/m.room.guest_access/`),
/// the read `guest_access.md` lets a guest's token make: Go to New Room's gate reads it for a guest, whose token reaches
/// no room summary (DESIGN [C60], the A32 extra).
extension DirectoryReader {
    /// Whether `room`'s guest access, as its state answers, lets a guest join: `allowsGuests` for `can_join`,
    /// `refusesGuests` for any other value of a `200` answer, and `unknown` for any error (a room the server cannot see,
    /// a refusal, a failure), which leaves the action offered.
    package func guestAccess(of room: RoomId, trace: TraceID = .random()) async -> SuccessorGuestAccess {
        guard let type = try? EventType("m.room.guest_access") else {
            return .unknown
        }
        let read = GetRoomStateWithKey(roomId: room, eventType: type, stateKey: StateKey(""), format: nil)
        do {
            let received = try await sender.read(read, scope: device.scope, options: Self.options(trace: trace, remote: nil, caching: .off))
            guard case .object(let content) = received.value, case .string(let value)? = content["guest_access"], value == "can_join" else {
                return .refusesGuests
            }
            return .allowsGuests
        } catch {
            return .unknown
        }
    }
}
