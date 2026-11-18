@testable import FabricAgentAccess
import FabricJSON
import FabricMCP
import Testing

/// `wait_for_events`' event schema (agent access 8.3, 15.5, 4.9): a tagged union over the waitable kinds, so a client
/// validates every event and sees which of its members are untrusted text.
struct WaitEventSchemaTests {
    /// One alternative per waitable kind, in the enum's order, told apart by its `kind` constant: each lists the common
    /// fields and every member of its kind's payload with the payload's own schema (the common field where a payload
    /// member shares its name, as the event carries it), requires the payload's required members and allows no other;
    /// so a `message`'s `text_preview` is listed with untrusted text's fixed sentence. The common fields include `link`,
    /// the message link beside every `event_id`.
    @Test func eachKindIsAnAlternativeWithItsPayloadsMembers() throws {
        // Arrange
        let kinds = WaitableKind.allCases.map(\.registration)
        let common: Set<String> = ["kind", "account", "revision", "conversation", "sender", "at", "event_id", "link"]

        // Act
        let alternatives = try #require(Self.object(WaitEvent.schema.value)?["oneOf"].flatMap(Self.array))

        // Assert
        #expect(alternatives.count == kinds.count)
        for (alternative, kind) in zip(alternatives, kinds) {
            let object = try #require(Self.object(alternative), "\(kind.name)")
            let properties = try #require(object["properties"].flatMap(Self.object), "\(kind.name)")
            let payload = try #require(Self.object(kind.payloadSchema), "\(kind.name)")
            let members = payload["properties"].flatMap(Self.object) ?? JSONObject()
            #expect(Set(properties.keys.map(\.rawValue)) == common.union(members.keys.map(\.rawValue)), "\(kind.name)")
            #expect(properties["kind"].flatMap(Self.object)?["const"] == .string(kind.name.rawValue))
            for member in members.members where !common.contains(member.key.rawValue) {
                #expect(properties[member.key] == member.value, "\(kind.name).\(member.key.rawValue)")
            }
            let required = Set(object["required"].flatMap(Self.array) ?? [])
            #expect(required.isSuperset(of: payload["required"].flatMap(Self.array) ?? []), "\(kind.name)")
            #expect(required.isSuperset(of: ["kind", "account", "revision"]), "\(kind.name)")
            #expect(object["additionalProperties"] == .bool(false), "\(kind.name)")
        }
        let message = try #require(alternatives.first.flatMap(Self.object)?["properties"].flatMap(Self.object)?["message"].flatMap(Self.object))
        let preview = message["properties"].flatMap(Self.object)?["text_preview"].flatMap(Self.object)
        #expect(preview?["description"].flatMap(Self.string)?.contains(UntrustedText.fixedDescription) == true)
    }

    /// `value`'s members when it is an object.
    private static func object(_ value: JSONValue) -> JSONObject? {
        guard case .object(let object) = value else {
            return nil
        }
        return object
    }

    /// `value`'s elements when it is an array.
    private static func array(_ value: JSONValue) -> [JSONValue]? {
        guard case .array(let elements) = value else {
            return nil
        }
        return elements
    }

    /// `value`'s text when it is a string.
    private static func string(_ value: JSONValue) -> String? {
        guard case .string(let text) = value else {
            return nil
        }
        return text
    }
}
