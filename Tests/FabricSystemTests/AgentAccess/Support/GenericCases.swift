import FabricCore
import FabricJSON
import FabricTestHarness
import Testing

/// The generic tests' cases (agent access 17.5): every `ToolCase` the scenario files register, read through the
/// generated `ToolCaseIndex`, so a new scenario file adds its cases to every generic test with no test edit. The
/// generated suites of `Generic/Generated/` take them one provider at a time (`<Provider>.toolCases`), which together
/// are these (`GenericKitTests.generatedSuitesCoverEveryCaseOfEveryBody`).
enum GenericCases {
    /// Every registered case, in the index's order and each provider's own.
    static var all: [ToolCase] {
        ToolCaseIndex.providers.flatMap { $0.toolCases }
    }
}

extension ToolCase: CustomTestStringConvertible {
    /// The tool and its registered literal arguments, so each parameterised case names itself in a report.
    var testDescription: String {
        let literals = arguments.keys.sorted().compactMap { name -> String? in
            guard case .literal(let value) = arguments[name] else {
                return nil
            }
            return "\(name)=\(String(decoding: value.encoded(), as: UTF8.self))"
        }
        return ([tool] + literals).joined(separator: " ")
    }
}

/// One listed tool as the generic tests read it from `tools/list` (agent access 5.7, 17.5): its hints and input schema.
struct ListedTool: Sendable {
    /// The wire name.
    let name: String
    /// `readOnlyHint`.
    let readOnly: Bool
    /// `idempotentHint`, absent for a read-only tool.
    let idempotent: Bool?
    /// The input schema's `properties`, by name.
    let properties: [String: JSONView]
    /// The input schema's `required` members.
    let required: [String]

    /// The tool `name` of a `listing()` answer; a tool the listing does not hold is a case for a tool the client cannot
    /// see, which the case runner reports.
    static func named(_ name: String, in listing: JSONView) throws -> ListedTool {
        guard let tool = try listing.member("listed").elements().first(where: { (try? $0.decode(String.self, at: "name")) == name }) else {
            throw CaseRunFailure.notListed(name)
        }
        let annotations = try? tool.member("annotations")
        let schema = try tool.member("inputSchema")
        var properties: [String: JSONView] = [:]
        for member in (try? schema.member("properties").members()) ?? [] {
            properties[member.key.rawValue] = member.value
        }
        return ListedTool(
            name: name, readOnly: (try? annotations?.decode(Bool.self, at: "readOnlyHint")) == true,
            idempotent: try? annotations?.decode(Bool.self, at: "idempotentHint"), properties: properties,
            required: (try? schema.decode([String].self, at: "required")) ?? [])
    }
}

/// Arguments a case does not register, synthesised from the listed input schema (agent access 17.4's
/// `ArgumentSynthesis`): only required members, each by its leaf's grammar. A leaf with no rule is a failure naming the
/// member, never a guess, so a new leaf type fails until it gains its rule (AA-T16's system side).
enum ArgumentSynthesis {
    /// A value for the required member `name` of `tool`.
    static func value(for name: String, of tool: ListedTool) throws -> JSONValue {
        guard let schema = tool.properties[name] else {
            throw CaseRunFailure.noSynthesisRule(tool: tool.name, member: name)
        }
        if let choices = try? schema.decode([String].self, at: "enum"), let first = choices.first {
            return .string(first)
        }
        switch try? schema.decode(String.self, at: "type") {
        case "integer":
            return .number(JSONNumber((try? schema.decode(Int64.self, at: "minimum")) ?? 0))
        case "boolean":
            return .bool(false)
        case "string":
            // An operation handle's grammar (`^op_` and 22 characters of base64url): a well-formed handle no operation has,
            // which every operation tool answers with `operation_not_found`.
            if (try? schema.decode(String.self, at: "pattern")) == "^op_[A-Za-z0-9_-]{22}$" {
                return .string("op_" + String(repeating: "A", count: 22))
            }
            throw CaseRunFailure.noSynthesisRule(tool: tool.name, member: name)
        default:
            throw CaseRunFailure.noSynthesisRule(tool: tool.name, member: name)
        }
    }
}

/// Why a case could not run.
enum CaseRunFailure: Error, Equatable {
    /// The case names a tool the client's listing does not hold.
    case notListed(String)
    /// A required member has no registered argument and its leaf no synthesis rule.
    case noSynthesisRule(tool: String, member: String)
    /// The case names a world role the standard world does not build yet.
    case roleNotBuilt(String)
    /// The case names an effect probe the kit does not read yet.
    case probeNotBuilt(String)
}

/// A case bound to the world (agent access 17.4): its arguments as the tool receives them and the rooms its room roles
/// took, so its setup and its probe act on the same rooms as its call.
struct BoundCase: Sendable {
    /// The case.
    let toolCase: ToolCase
    /// The arguments, registered roles bound and the rest synthesised.
    let arguments: JSONObject
    /// The rooms the case's room roles were bound to.
    let rooms: BoundRooms
}

extension MCPScenario {
    /// Binds `toolCase` for `tool`: each registered role to the world's identifier (a scratch room taken once per case),
    /// each literal as given, each required member it does not register synthesised, and `wait_seconds: 0` for a tool
    /// that takes it, so a command answers at once; then runs the case's setup over the bound rooms.
    func bind(_ toolCase: ToolCase, for tool: ListedTool) async throws -> BoundCase {
        var rooms: [WorldRoom: RoomId] = [:]
        var arguments = JSONObject()
        for name in toolCase.arguments.keys.sorted() {
            guard let argument = toolCase.arguments[name] else {
                continue
            }
            arguments[JSONKey(name)] = try value(of: argument, rooms: &rooms)
        }
        for name in tool.required where arguments[JSONKey(name)] == nil {
            arguments[JSONKey(name)] = try ArgumentSynthesis.value(for: name, of: tool)
        }
        if tool.properties["wait_seconds"] != nil {
            arguments["wait_seconds"] = 0
        }
        let bound = BoundRooms(byRole: rooms)
        if let setup = toolCase.setup {
            try await setup(self, bound)
        }
        return BoundCase(toolCase: toolCase, arguments: arguments, rooms: bound)
    }

    /// The world's value of `argument`; a room role takes its room once per case.
    private func value(of argument: ToolArgument, rooms: inout [WorldRoom: RoomId]) throws -> JSONValue {
        switch argument {
        case .literal(let value):
            return value
        case .person(.bob):
            return .string(world.bob.userID.rawValue)
        case .person(.carol):
            return .string(world.carol.userID.rawValue)
        case .room(let role):
            if let room = rooms[role] {
                return .string(room.rawValue)
            }
            let room: RoomId
            switch role {
            case .plain: room = world.plainRoom
            case .scratch: room = try scratchRoom()
            case .encrypted: throw CaseRunFailure.roleNotBuilt("the encrypted room")
            }
            rooms[role] = room
            return .string(room.rawValue)
        case .ownDevice:
            throw CaseRunFailure.roleNotBuilt("the pool of fresh devices")
        case .event:
            throw CaseRunFailure.roleNotBuilt("events of the world")
        case .freshName:
            throw CaseRunFailure.roleNotBuilt("fresh names")
        case .file:
            throw CaseRunFailure.roleNotBuilt("the file corpus")
        }
    }

    /// What `probe` reads now (agent access 17.4): for `.stateEvent` and `.message`, how many such events the room's
    /// newest 100 hold at the server as alice reads them; `nil` for the default probe, whose oracle is the requests log,
    /// and for `.answer`, whose oracle reads the call's answer.
    func reading(of probe: EffectProbe, rooms: BoundRooms) async throws -> Int? {
        switch probe {
        case .proxyLog:
            return nil
        case .stateEvent(let type, let role):
            return try await roomEvents(in: rooms.room(role)).filter { $0.type == type && $0.isState }.count
        case .message(let role):
            return try await roomEvents(in: rooms.room(role)).filter { $0.type == "m.room.message" && !$0.isState }.count
        case .media:
            throw CaseRunFailure.probeNotBuilt("media")
        case .toDevice:
            throw CaseRunFailure.probeNotBuilt("toDevice")
        case .answer:
            return nil
        }
    }

    /// The scenario's value of `value`, as a case's setup gives it and its probe reads it back.
    func value(of value: SetupValue) -> String {
        switch value {
        case .tenantName(let base): rig.tenant.name(base)
        }
    }

    /// The newest 100 events of `room` as alice reads them at the server, oldest first.
    func roomEvents(in room: RoomId) async throws -> [ServerEvent] {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: ["dir": "b", "limit": "100"]),
            as: world.alice.user
        ).requiring(status: 200..<300, path: "messages")
        return try response.document().root.member("chunk").elements().reversed().map { event in
            ServerEvent(type: try event.decode(String.self, at: "type"), isState: (try? event.decode(String.self, at: "state_key")) != nil)
        }
    }
}

/// One event of a room as the server returns it: its type and whether it is a state event.
struct ServerEvent: Sendable, Equatable {
    /// The event type.
    let type: String
    /// Whether it has a `state_key`.
    let isState: Bool
}
