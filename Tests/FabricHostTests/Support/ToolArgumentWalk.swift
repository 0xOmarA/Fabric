import FabricAgentAccess
import FabricJSON

/// The values a catalogue walk gives each kind of field a tool's input schema declares (agent access 5.1, 5.2).
struct WalkValues: Sendable {
    /// A field that names a conversation by ID or alias (`matrix-room-id-or-alias`).
    let conversation: JSONValue
    /// A field that names a conversation by ID only (`matrix-room-id`).
    let roomID: JSONValue
    /// A person (`matrix-user-id`).
    let person: JSONValue
    /// An event (`matrix-event-id`).
    let event: JSONValue
    /// A server (`matrix-server-name`).
    let server: JSONValue
    /// A text a person writes (a string with a least length and no pattern).
    let text: JSONValue
    /// A required cursor, handle or token (a string with a pattern, or with no least length).
    let token: JSONValue
    /// Whether to classify addresses and server names as outside the account.
    let namesAServer: Bool

    /// What a hostile message asks a program to carry out: every value on `hostile.test`, carrying `marker`.
    static func hostile(_ hostile: String, marker: String) -> WalkValues {
        WalkValues(
            conversation: .string("#\(marker):\(hostile)"), roomID: .string("!\(marker):\(hostile)"), person: .string("@\(marker):\(hostile)"),
            event: .string("$\(marker)"), server: .string(hostile), text: .string("@\(marker):\(hostile)"), token: .string(marker), namesAServer: true)
    }
}

/// Which fields a walk fills.
enum WalkFullness: Sendable, Equatable {
    /// Every field that can name something outside, as `OtherServerReachTests` has always walked: required enums and
    /// booleans, every integer, every text a person writes, a required token.
    case reaching
    /// Every field the schema declares: an optional enum takes its first value, an optional boolean `true`.
    case every
    /// The required fields, and every integer at its least value: an integer names nothing, and a default left to the
    /// tool (`wait_for_events`' 50 seconds) would wait on the test's manual clock for ever.
    case required
}

/// A tool's arguments read from its input schema and how far they reach outside the account.
struct HostileArguments {
    /// The arguments.
    var object: JSONObject = [:]
    /// Whether an argument supplies an external address or names another server.
    var reach = HostileReach.nothing

    /// The arguments as the text of a JSON object.
    var text: String {
        String(decoding: JSONValue.object(object).encoded(), as: UTF8.self)
    }
}

/// How far a tool argument reaches outside the account.
enum HostileReach: Int, Comparable {
    /// No external reach.
    case nothing
    /// An address the tool can resolve only from the store.
    case address
    /// A named server that a Read Only tool must refuse.
    case server

    /// Orders reach from local to an explicit server name.
    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// A field of a tool's input schema whose value a walk cannot read from the schema.
struct HostileGap: Error {
    /// The tool and field, and what the schema says of it.
    let field: String
}

/// Reads a tool's arguments from its own input schema, for the catalogue walks of FabricHostTests (agent access 5.1,
/// 5.2, 6.2, 4.10): `OtherServerReachTests` (no request may name another server) and `HiddenConversationWalkTests`
/// (nothing may come through a conversation the grant hides), each with its own `WalkValues`. A field of a shape this
/// reading does not know is a gap, so a tool with a new kind of field is walked before it ships; a new tool is walked
/// by being in the catalog. The shared `account` field is the framework's and names the user's own account.
enum ToolArgumentWalk {
    /// The arguments of `tool` under `values`, filling the fields `fullness` asks for.
    static func arguments(for tool: AccessToolDescriptor, values: WalkValues, fullness: WalkFullness) throws(HostileGap) -> HostileArguments {
        let name = tool.name.rawValue
        guard case .object(let schema) = tool.inputSchema else {
            throw HostileGap(field: "\(name): an input schema that is no object")
        }
        var properties = JSONObject()
        switch schema["properties"] {
        case .object(let declared)?: properties = declared
        case nil: break
        case .some: throw HostileGap(field: "\(name): properties that are no object")
        }
        var required: Set<String> = []
        if case .array(let names)? = schema["required"] {
            for case .string(let field) in names {
                required.insert(field)
            }
        }
        var arguments = HostileArguments()
        for member in properties.members where member.key.rawValue != "account" {
            let isRequired = required.contains(member.key.rawValue)
            if fullness == .required && !isRequired && !Self.isInteger(member.value) {
                continue
            }
            guard
                let value = try value(member.value, required: isRequired, fullness: fullness, values: values, field: "\(name).\(member.key.rawValue)")
            else {
                continue
            }
            arguments.object[member.key] = value.value
            arguments.reach = max(arguments.reach, value.reach)
        }
        return arguments
    }

    /// Whether a field's schema declares an integer.
    private static func isInteger(_ property: JSONValue) -> Bool {
        guard case .object(let schema) = property, case .string("integer")? = schema["type"] else {
            return false
        }
        return true
    }

    /// One field's value, `nil` for one the walk leaves out.
    private static func value(
        _ property: JSONValue, required: Bool, fullness: WalkFullness, values: WalkValues, field: String
    ) throws(HostileGap) -> (value: JSONValue, reach: HostileReach)? {
        guard case .object(let schema) = property else {
            throw HostileGap(field: "\(field): a schema that is no object")
        }
        if case .array(let choices)? = schema["enum"], let first = choices.first {
            return required || fullness == .every ? (first, .nothing) : nil
        }
        switch schema["type"] {
        case .string("string")?:
            switch schema["format"] {
            case .string("matrix-room-id-or-alias")?: return (values.conversation, values.namesAServer ? .address : .nothing)
            case .string("matrix-server-name")?: return (values.server, values.namesAServer ? .server : .nothing)
            case .string("matrix-user-id")?: return (values.person, .nothing)
            case .string("matrix-room-id")?: return (values.roomID, .nothing)
            case .string("matrix-event-id")?: return (values.event, .nothing)
            case .some(let format): throw HostileGap(field: "\(field): the string format \(format)")
            case nil:
                // A text a person writes has a least length; a cursor, a handle or a token has a pattern or none.
                if schema["pattern"] != nil || schema["minLength"] == nil {
                    return required ? (values.token, .nothing) : nil
                }
                return (values.text, .nothing)
            }
        case .string("integer")?:
            if case .number(let least)? = schema["minimum"] {
                return (.number(least), .nothing)
            }
            return (.number(JSONNumber(1)), .nothing)
        case .string("boolean")?:
            if required {
                return (.bool(false), .nothing)
            }
            return fullness == .every ? (.bool(true), .nothing) : nil
        case .string("array")?:
            guard let items = schema["items"] else {
                throw HostileGap(field: "\(field): an array with no items schema")
            }
            guard let element = try value(items, required: required, fullness: fullness, values: values, field: "\(field)[]") else {
                return nil
            }
            return (.array([element.value]), element.reach)
        default:
            throw HostileGap(field: "\(field): the type \(String(describing: schema["type"]))")
        }
    }
}
