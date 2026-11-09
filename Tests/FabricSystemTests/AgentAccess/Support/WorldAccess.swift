import FabricCore
import FabricTestHarness

/// The scenario's way into the world's parts (agent access 17.3): a part a case names is built at the server the first
/// time, and the rig then settles, so its news reached the owner before the case acts on it.
extension MCPScenario {
    /// The value `read` gives of the world's parts, settling first when it built a part.
    func worldPart<Value: Sendable>(_ read: (WorldParts) async throws -> Value) async throws -> Value {
        let before = await parts.builtCount
        let value = try await read(parts)
        if await parts.builtCount != before {
            try await rig.settle()
        }
        return value
    }

    /// Builds `part` unless it is built, and settles when it built it.
    func build(_ part: WorldPart) async throws {
        if try await parts.build(part) {
            try await rig.settle()
        }
    }

    /// nio's `person`, started on first use.
    func nio(_ person: WorldPerson) async throws -> NioPeer {
        try await parts.nio(person)
    }

    /// A fresh second device of alice's from the pool, never handed out before; the rig settles after its login, so
    /// the owner has seen alice's new device.
    func freshDevice() async throws -> FreshDevice {
        let device = try await parts.freshDevice()
        try await rig.settle()
        return device
    }

    /// A scratch room of the world no earlier call took, or, once the prebuilt pool is taken, a new one alice creates and
    /// bob joins at the server, after which the rig settles (agent access 17.3's pool, grown on demand).
    func takeScratchRoom() async throws -> RoomId {
        if let room = try? scratchRoom() {
            return room
        }
        let room = try await rig.room(createdBy: world.alice.user, joining: [world.bob])
        try await rig.settle()
        return room
    }
}
