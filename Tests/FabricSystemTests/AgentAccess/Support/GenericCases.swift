import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Testing

enum GenericCases {
    static let providers: [any ToolCaseProvider.Type] = [
        CancelOperationToolTests.self,
        FixtureCommandToolTests.self,
        FixtureConfirmToolTests.self,
        FixtureDevicePreferenceToolTests.self,
        FixtureFailToolTests.self,
        FixtureGatedToolTests.self,
        FixtureLongToolTests.self,
        FixtureMisclassedToolTests.self,
        FixtureModerateToolTests.self,
        FixtureNumbersToolTests.self,
        FixturePostStepToolTests.self,
        FixtureRaiseToolTests.self,
        FixtureRoomGatedToolTests.self,
        FixtureStepToolTests.self,
        FixtureTallyToolTests.self,
        FixtureUploadToolTests.self,
        FixtureWhoamiToolTests.self,
        GetConversationToolTests.self,
        GetMessageToolTests.self,
        GetMyProfileToolTests.self,
        GetOperationToolTests.self,
        JoinConversationToolTests.self,
        ListAccountsToolTests.self,
        ListConversationsToolTests.self,
        MessagePersonToolTests.self,
        ReadMessagesToolTests.self,
        RenameConversationToolTests.self,
        RespondToInviteToolTests.self,
        SearchPeopleToolTests.self,
        SearchPublicRoomsToolTests.self,
        SendMessageToolTests.self,
        SetDisplayNameToolTests.self,
        WaitForEventsToolTests.self,
    ]

    static var all: [ToolCase] {
        providers.flatMap { $0.toolCases }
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
/// `ArgumentSynthesis`): only required members, each by its leaf's grammar or a world role. Every identifier leaf has a
/// rule (a room, a user, an event, a device, an alias, a server name, an operation handle, a cursor, an MXC URI, a
/// request ID, a snake_case code), so a room or user ID no case registers is the world's, never `noSynthesisRule`;
/// text with no grammar is a fresh name and a file input the corpus JPEG. A leaf with no rule (an object or array of
/// another shape, a string whose grammar no rule knows) is a failure naming the member, never a guess, so a new leaf
/// type fails until it gains its rule (AA-T16's system side).
enum ArgumentSynthesis {
    /// The rule for the required member `name` of `tool`.
    static func rule(for name: String, of tool: ListedTool) throws -> SynthesisRule {
        guard let schema = tool.properties[name] else {
            throw CaseRunFailure.noSynthesisRule(tool: tool.name, member: name)
        }
        guard let rule = rule(for: schema) else {
            throw CaseRunFailure.noSynthesisRule(tool: tool.name, member: name)
        }
        return rule
    }

    /// The rule for one leaf's schema, `nil` for a leaf with none.
    static func rule(for schema: JSONView) -> SynthesisRule? {
        if let choices = try? schema.decode([String].self, at: "enum"), let first = choices.first {
            return .literal(.string(first))
        }
        switch try? schema.decode(String.self, at: "type") {
        case "object":
            // A file input's grammar (`FileInput`: `path` or `base64`): the corpus JPEG.
            let members = Set(((try? schema.member("properties").members()) ?? []).map(\.key.rawValue))
            return members.isSuperset(of: ["path", "base64"]) ? .role(.file(.jpeg)) : nil
        case "integer":
            return .literal(.number(JSONNumber((try? schema.decode(Int64.self, at: "minimum")) ?? 0)))
        case "boolean":
            return .literal(.bool(false))
        case "string":
            return stringRule(format: try? schema.decode(String.self, at: "format"), pattern: try? schema.decode(String.self, at: "pattern"),
                description: try? schema.decode(String.self, at: "description"))
        default:
            return nil
        }
    }

    /// An identifier leaf's rule by its `format`, its `pattern` or, for an opaque cursor, its description.
    private static func stringRule(format: String?, pattern: String?, description: String?) -> SynthesisRule? {
        switch format {
        case "matrix-room-id", "matrix-room-id-or-alias": return .role(.room(.plain))
        case "matrix-user-id": return .role(.person(.bob))
        case "matrix-event-id": return .role(.event(.latestIn(.plain)))
        case "matrix-device-id": return .role(.ownDevice(.fresh))
        case "matrix-room-alias": return .publicAlias
        case "matrix-server-name": return .serverName
        case "matrix-mxc-uri": return .mediaURI
        default: break
        }
        switch pattern {
        // An operation handle's grammar (`^op_` and 22 characters of base64url): a well-formed handle no operation has,
        // which every operation tool answers with `operation_not_found`.
        case "^op_[A-Za-z0-9_-]{22}$": return .literal(.string("op_" + String(repeating: "A", count: 22)))
        // A request ID's grammar: one no earlier call used.
        case "^[A-Za-z0-9_.-]{1,64}$": return .requestID
        // A snake_case code's grammar (`OperationCode`, e.g. `fixture_confirm`'s `question`): a code of the kit's own.
        case "^[a-z][a-z0-9_]*$": return .literal("kit_code")
        case let pattern? where pattern.hasPrefix("^#"): return .publicAlias
        case let pattern? where pattern.hasPrefix("^mxc://"): return .mediaURI
        default: break
        }
        // A cursor is opaque and has no grammar: a value no listing gave, which a paged tool or a wait answers with
        // `invalid_cursor`.
        if pattern == nil, format == nil, description?.contains("opaque cursor") == true {
            return .literal("kit-unknown-cursor")
        }
        // Text with no grammar of its own (a message, a name): a name no earlier case used.
        if pattern == nil, format == nil {
            return .role(.freshName)
        }
        return nil
    }
}

/// How one argument is synthesised (agent access 17.4): a literal its grammar gives, a world role, or a value the
/// world makes when it is first asked for.
enum SynthesisRule: Sendable, Equatable {
    /// This value.
    case literal(JSONValue)
    /// The world's value of this role.
    case role(ToolArgument)
    /// The world's public room's alias.
    case publicAlias
    /// The tenant's server name.
    case serverName
    /// A well-formed MXC URI of the tenant's server that names no media.
    case mediaURI
    /// A request ID no earlier call used.
    case requestID
}

/// Why a case could not run.
enum CaseRunFailure: Error, Equatable {
    /// The case names a tool the client's listing does not hold.
    case notListed(String)
    /// A required member has no registered argument and its leaf no synthesis rule.
    case noSynthesisRule(tool: String, member: String)
    /// The case names a world role the world cannot give (an event of a room that has none).
    case roleNotBuilt(String)
    /// An event cursor was asked for with no client to take it through (`ToolArgument.eventCursorBeforeSetup`).
    case cursorWithoutCaller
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
    /// Binds `toolCase` for `tool`: each registered role to the world's identifier (a scratch room taken once per case,
    /// a world part built when a role first names it), each literal as given, each required member it does not
    /// register synthesised by its leaf's rule, and `wait_seconds: 0` for a tool that takes it, so a command answers at
    /// once; then runs the case's setup over the bound rooms unless `runningSetup` is false. `caller` is the client that
    /// will make the call, which `.eventCursorBeforeSetup` takes its cursor through; without it that argument is left out.
    func bind(_ toolCase: ToolCase, for tool: ListedTool, runningSetup: Bool = true, caller: MCPClientPeer? = nil) async throws -> BoundCase {
        var rooms: [WorldRoom: RoomId] = [:]
        var arguments = JSONObject()
        for name in toolCase.arguments.keys.sorted() {
            guard let argument = toolCase.arguments[name] else {
                continue
            }
            if argument == .eventCursorBeforeSetup {
                if let caller {
                    arguments[JSONKey(name)] = .string(try await eventCursor(of: caller))
                }
                continue
            }
            arguments[JSONKey(name)] = try await value(of: argument, rooms: &rooms)
        }
        for name in tool.required where arguments[JSONKey(name)] == nil {
            arguments[JSONKey(name)] = try await value(of: try ArgumentSynthesis.rule(for: name, of: tool), rooms: &rooms)
        }
        if tool.properties["wait_seconds"] != nil {
            arguments["wait_seconds"] = 0
        }
        let bound = BoundRooms(byRole: rooms)
        if runningSetup, let setup = toolCase.setup {
            try await setup(self, bound)
        }
        return BoundCase(toolCase: toolCase, arguments: arguments, rooms: bound)
    }

    /// The world's value of a synthesis rule.
    func value(of rule: SynthesisRule, rooms: inout [WorldRoom: RoomId]) async throws -> JSONValue {
        switch rule {
        case .literal(let value): return value
        case .role(let argument): return try await value(of: argument, rooms: &rooms)
        case .publicAlias: return .string(try await worldPart { try await $0.publicAlias() })
        case .serverName: return .string(rig.tenant.serverName)
        case .mediaURI: return .string("mxc://\(rig.tenant.serverName)/kitNoSuchMedia")
        case .requestID: return .string("kit-request-\(await parts.freshName().filter { $0.isLetter || $0.isNumber })")
        }
    }

    /// The world's value of `argument`; a room role takes its room once per case.
    func value(of argument: ToolArgument, rooms: inout [WorldRoom: RoomId]) async throws -> JSONValue {
        switch argument {
        case .literal(let value):
            return value
        case .person(.bob):
            return .string(world.bob.userID.rawValue)
        case .person(.carol):
            return .string(world.carol.userID.rawValue)
        case .room(let role):
            return .string(try await room(role, rooms: &rooms).rawValue)
        case .ownDevice(.fresh):
            return .string(try await freshDevice().account.deviceID.rawValue)
        case .event(.latestIn(let role)):
            let room = try await room(role, rooms: &rooms)
            return .string(try await latestEvent(in: room))
        case .messageLink(.latestIn(let role)):
            let room = try await room(role, rooms: &rooms)
            return .string(Self.messageLink(try await latestEvent(in: room), in: room))
        case .freshName:
            return .string(await parts.freshName())
        case .file(let file):
            let url = try await parts.corpusFile(file)
            return ["path": .string(url.path(percentEncoded: false)), "name": .string(file.fileName)]
        case .directorySearchTerm:
            try await build(.publicRoom)
            try await build(.directoryEntries)
            return .string(rig.tenant.name(""))
        case .eventCursorBeforeSetup:
            throw CaseRunFailure.cursorWithoutCaller
        }
    }

    /// A matrix.to link to `event` in `room`, every component percent-encoded as Copy Link writes it.
    static func messageLink(_ event: String, in room: RoomId) -> String {
        var kept = CharacterSet.alphanumerics
        kept.insert(charactersIn: "-._~!$:@")
        let encode = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: kept) ?? text }
        return "https://matrix.to/#/\(encode(room.rawValue))/\(encode(event))"
    }

    /// A cursor `client` takes now: a wait that answers at once (`timeout_seconds: 0`, from now), its `cursor`.
    func eventCursor(of client: MCPClientPeer) async throws -> String {
        try await client.callTool("wait_for_events", arguments: ["timeout_seconds": 0]).member("structured").decode(String.self, at: "cursor")
    }

    /// The room `role` is bound to in this case, taking it once.
    private func room(_ role: WorldRoom, rooms: inout [WorldRoom: RoomId]) async throws -> RoomId {
        if let room = rooms[role] {
            return room
        }
        let room: RoomId
        switch role {
        case .plain: room = plainRoleRoom
        case .scratch: room = try await takeScratchRoom()
        case .encrypted: room = try await worldPart { try await $0.room(.encryptedRoom) }
        }
        rooms[role] = room
        return room
    }

    /// The newest event of `room` as alice reads it at the server.
    func latestEvent(in room: RoomId) async throws -> String {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: ["dir": "b", "limit": "1"]),
            as: world.alice.user
        ).requiring(status: 200..<300, path: "messages")
        guard let event = try response.document().root.member("chunk").elements().first else {
            throw CaseRunFailure.roleNotBuilt("an event of \(room.rawValue)")
        }
        return try event.decode(String.self, at: "event_id")
    }

    /// What `probe` reads now (agent access 17.4): for `.stateEvent` and `.message`, how many such events the room's
    /// newest 100 hold at the server as alice reads them; for `.media`, how many attachment events of the room nio's bob
    /// reads whose bytes he downloads (and decrypts) at the size the event states; for `.toDevice`, how many to-device
    /// messages of the type bob's nio device received after one sync; `nil` for the default probe, whose oracle is the
    /// requests log, and for `.answer`, whose oracle reads the call's answer.
    func reading(of probe: EffectProbe, rooms: BoundRooms) async throws -> Int? {
        switch probe {
        case .proxyLog:
            return nil
        case .stateEvent(let type, let role):
            return try await roomEvents(in: rooms.room(role)).filter { $0.type == type && $0.isState }.count
        case .message(let role):
            return try await roomEvents(in: rooms.room(role)).filter { $0.type == "m.room.message" && !$0.isState }.count
        case .media(let role):
            return try await attachmentsBobDownloads(in: rooms.room(role)).count
        case .toDevice(let type):
            let bob = try await nio(.bob)
            try await bob.syncOnce()
            return bob.toDeviceReceived.filter { $0.type == type }.count
        case .answer:
            return nil
        }
    }

    /// The scenario's value of `value`, as a case's setup gives it and its probe reads it back: under AA-G17 the setup
    /// marker followed by the value (`markSetupValues(with:)`).
    func value(of value: SetupValue) -> String {
        let plain =
            switch value {
            case .tenantName(let base): rig.tenant.name(base)
            }
        return setupValueMarker.map { "\($0) \(plain)" } ?? plain
    }

    /// The attachment events of `room` as nio's bob reads them whose bytes he downloads, decrypting an encrypted one,
    /// at the size the event's `info.size` states, oldest first: what the `.media` probe counts.
    func attachmentsBobDownloads(in room: RoomId) async throws -> [FetchedMedia] {
        let bob = try await nio(.bob)
        var fetched: [FetchedMedia] = []
        for event in try await bob.roomEvents(in: room) where event.type == "m.room.message" && !event.isState {
            guard let content = event.content, let type = try? content.decode(String.self, at: "msgtype"), Self.attachmentTypes.contains(type),
                let size = try? content.member("info").decode(Int.self, at: "size")
            else {
                continue
            }
            let file = try? content.member("file").value()
            guard let url = (try? content.decode(String.self, at: "url")) ?? (try? content.member("file").decode(String.self, at: "url")) else {
                continue
            }
            let media = try await bob.fetchMedia(url: url, file: file)
            if media.length == size {
                fetched.append(media)
            }
        }
        return fetched
    }

    /// The `msgtype`s of an attachment.
    static let attachmentTypes: Set<String> = ["m.image", "m.file", "m.video", "m.audio"]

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
