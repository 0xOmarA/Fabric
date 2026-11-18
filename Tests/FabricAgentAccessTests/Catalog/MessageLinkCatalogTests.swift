import FabricAgentAccess
import FabricCore
import FabricJSON
import Testing

/// Every message a program is given comes with its link (agent access 15; the owner's request of 2026-11-17: "give me a
/// link to this message"): read from the production catalog itself, so a new tool, outcome or event kind is checked
/// with no edit here. In every output schema, every command outcome and every event kind's payload, an object that
/// names an event by `id` or `event_id` (format `matrix-event-id`) also holds `link`, of format `matrix-permalink` with
/// the labelled identifier's sentence, since a link is built from identifiers a server chose (agent access 4.9). The
/// breaches: only `search_messages` gave a link, and `read_messages`, `list_conversations`, `wait_for_events` and the
/// sends gave the bare event ID, which a person cannot open; then the links were not marked as data, so a program could
/// not tell a server's text in them from Fabric's.
@Suite
struct MessageLinkCatalogTests {
    /// The walk over the whole catalog finds no object that names an event without its link, and finds objects that
    /// carry one in the places that return messages.
    @Test func everyObjectThatNamesAMessageCarriesItsLink() throws {
        // Arrange
        let catalog = try AccessCatalog.production()
        var schemas: [(String, JSONValue)] = catalog.descriptors.map { ($0.name.rawValue, $0.outputSchema) }
        for descriptor in catalog.descriptors {
            if case .command(let outcome) = descriptor.kind {
                schemas.append(("\(descriptor.name.rawValue) outcome", outcome))
            }
        }
        schemas += catalog.eventKinds.map { ("event \($0.name.rawValue)", $0.payloadSchema) }

        // Act
        var missing: [String] = []
        var linked: Set<String> = []
        for (place, schema) in schemas {
            Self.walk(schema, at: place, missing: &missing, linked: &linked)
        }

        // Assert
        #expect(missing.isEmpty, "objects that name an event without a link marked as data: \(missing)")
        for place in ["read_messages", "list_conversations", "get_message", "send_message outcome", "message_person outcome", "event message", "event mention"] {
            #expect(linked.contains(place), "\(place) carries no link")
        }
    }

    /// Records each object under `schema` that holds an event ID as `id` or `event_id` without a `link` member of format
    /// `matrix-permalink` whose description carries the labelled identifier's sentence, and each place where one does.
    static func walk(_ schema: JSONValue, at place: String, missing: inout [String], linked: inout Set<String>) {
        switch schema {
        case .object(let object):
            if case .object(let properties)? = object["properties"] {
                let names = properties.members.compactMap { member -> String? in
                    guard ["id", "event_id"].contains(member.key.rawValue), case .object(let field) = Self.leaf(member.value),
                        field["format"] == .string("matrix-event-id")
                    else {
                        return nil
                    }
                    return member.key.rawValue
                }
                if !names.isEmpty {
                    if case .object(let link)? = properties["link"].map(Self.leaf), link["format"] == .string("matrix-permalink"),
                        case .string(let description)? = link["description"], description.contains(LabelledIdentifier.fixedDescription)
                    {
                        linked.insert(place)
                    } else {
                        missing.append("\(place): \(names)")
                    }
                }
            }
            for member in object.members {
                walk(member.value, at: place, missing: &missing, linked: &linked)
            }
        case .array(let values):
            for value in values {
                walk(value, at: place, missing: &missing, linked: &linked)
            }
        default:
            break
        }
    }

    /// A property's own schema: the non-null branch of an optional's `anyOf`/`oneOf`, or the schema itself.
    static func leaf(_ schema: JSONValue) -> JSONValue {
        guard case .object(let object) = schema else {
            return schema
        }
        for key in ["anyOf", "oneOf"] {
            if case .array(let branches)? = object[JSONKey(key)] {
                for branch in branches {
                    if case .object(let candidate) = branch, candidate["type"] != .string("null") {
                        return branch
                    }
                }
            }
        }
        return schema
    }
}
