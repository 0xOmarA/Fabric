package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

extension ConversationReader {
    /// Whether the room's stored `m.room.name` already is `name`, byte for byte; false when the store has no name or
    /// cannot say, so a caller sends the change and the server settles it.
    package func nameIs(_ name: UserText) async throws(StoreFailure) -> Bool {
        guard case .known(let content) = try await stateContent(of: try Self.type("m.room.name"), at: StateKey("")),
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
