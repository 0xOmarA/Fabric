package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// A room's text settings as state events (agent access 5.11, 6.5; DC 9.7): whether the room's name already is a
/// given name, read from the stored state, and the `SetStateCommand` (`sync.setState`) Room Settings submits for a
/// name, a topic or any one-member text setting. Room Settings (through `CommandRoomSettings` in FabricAppRole) and
/// agent access's `rename_conversation` build their state events here, so the two never differ; names are compared as
/// `UserText` inside this type, never as strings in a tool.
///
/// ```swift
/// let settings = try await account.room(RoomSettingsStates.self, in: visible)
/// if try await settings.nameIs(name) { return .alreadyDone(...) }
/// let command = try settings.nameCommand(name)
/// ```
package struct RoomSettingsStates: AgentRoomReadable {
    /// The room.
    package let room: VisibleRoom
    /// Its stored facts.
    private let facts: RoomFactsRepository

    /// The settings of `room` over `scope`'s readers.
    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.room = room
        facts = RoomFactsRepository(scope: scope, room: room)
    }

    /// Whether the room's stored `m.room.name` already is `name`, byte for byte; false when the store has no name or
    /// cannot say, so a caller sends the change and the server settles it.
    package func nameIs(_ name: UserText) async throws(StoreFailure) -> Bool {
        guard case .known(let content) = try await facts.stateContent(of: try Self.type("m.room.name"), at: StateKey("")),
            case .object(let object) = content, case .string(let stored)? = object["name"]
        else {
            return false
        }
        return UserText(stored) == name
    }

    /// The `m.room.name` command that names the room `name`.
    package func nameCommand(_ name: UserText) throws(CommandSubmitFailure) -> SetStateCommand {
        try Self.textCommand("m.room.name", member: "name", value: name.revealForDisplay(), in: room.id)
    }

    /// The state command of a one-member text setting (`m.room.name`'s `name`, `m.room.topic`'s `topic`): `type` at
    /// the empty state key with `{member: value}`.
    package static func textCommand(_ type: String, member: JSONKey, value: JSONValue, in room: RoomId) throws(CommandSubmitFailure) -> SetStateCommand {
        let content = JSONObject(members: [JSONObject.Member(key: member, value: value)])
        do throws(StoreFailure) {
            return SetStateCommand(room: room, eventType: try Self.type(type), stateKey: StateKey(""), content: content)
        } catch {
            throw .storage(error)
        }
    }

    /// The state command of a one-member text setting whose value is `text`.
    package static func textCommand(_ type: String, member: JSONKey, value text: String, in room: RoomId) throws(CommandSubmitFailure)
        -> SetStateCommand
    {
        try textCommand(type, member: member, value: .string(text), in: room)
    }

    /// The event type `name`, which this file's constants always satisfy.
    private static func type(_ name: String) throws(StoreFailure) -> EventType {
        do throws(IdentifierError) {
            return try EventType(name)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "\(name) is not a valid state type"))
        }
    }
}
