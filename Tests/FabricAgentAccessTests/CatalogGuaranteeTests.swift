import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricTestScratchTesting
import Foundation
import Testing

/// The framework rules every production tool gets because the framework, not the tool, enforces them (agent access 4.2,
/// 4.4, 5.2, 5.5, 5.6, 5.9, 11), checked in process for every tool of `AccessCatalog.productionEntries` through
/// `AccessServer` itself.
///
/// A tool can only enter the catalog as a `QueryTool`, `PagedTool`, `CommandTool` or `OperationTool`, erased once into
/// `AnyAccessTool` whose one entry point is `CallPipeline`: steps 1 to 5 and step 16 run in `AccessServer.dispatch`
/// for every call, steps 6 to 15 in the pipeline around the body, and a body receives an input already decoded and
/// checked. So each rule below is proved once here, over every tool's own declarations (its listed schema, base scope
/// and account field), and no tool needs a process-level test of it. These replace the generated system families
/// AA-G3 (malformed arguments), AA-G5 (scope in every layer), AA-G7 (every call audited) and AA-G20 (ungranted accounts),
/// which proved the same rules once per tool and protocol era through real processes.
@Suite(.scratchDirectory)
struct CatalogGuaranteeTests {
    /// The production catalog.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog(entries: AccessCatalog.productionEntries)
    }

    /// The production tools' names, in catalog order: each sweep's cases, so a failure names its tool. Empty only when
    /// the catalog does not build, which `productionCatalogBuildsWithItsTools` reports.
    static let toolNames: [String] = ((try? AccessCatalog(entries: AccessCatalog.productionEntries))?.descriptors ?? []).map(\.name.rawValue)

    /// The descriptor of `tool`.
    private static func descriptor(_ tool: String) throws -> AccessToolDescriptor {
        try #require(try catalog().descriptors.first { $0.name.rawValue == tool })
    }

    /// The catalog every sweep runs over builds and holds tools.
    @Test func productionCatalogBuildsWithItsTools() throws {
        // Arrange
        // Act
        let descriptors = try Self.catalog().descriptors

        // Assert
        #expect(!descriptors.isEmpty)
        #expect(descriptors.map(\.name.rawValue) == Self.toolNames)
    }

    /// Alice's first account at `scope`.
    private static func alice(_ scope: AccessScope) -> ClientStanding {
        AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: scope)])
    }

    /// Facts of a member of a v1.16 server, joined to the design room as an admin; bob's account is on this Mac too.
    private static func facts() throws -> FixedFacts {
        FixedFacts(
            accounts: [AccessWorld.aliceKey: AccessWorld.member(), AccessWorld.bobKey: AccessWorld.member()],
            rooms: [AccessWorld.room: try AccessWorld.joined(levels: #"{"users":{"@alice:example.org":100}}"#)])
    }

    /// A fresh world and its server over the production catalog with `standing` for the approved principal: fresh rate
    /// buckets, so no call of a sweep is refused for an earlier one's.
    private static func world(_ standing: ClientStanding) throws -> (CommandWorld, AccessServer) {
        let world = CommandWorld()
        return (world, world.server(try catalog(), standings: ["approved": standing], facts: try facts()))
    }

    /// The trace entries a call that stops at step 6 never makes: a fact read, a room read, the activity assertion, a
    /// body's index row, a submission or an operation lookup.
    private static let laterSteps = ["facts", "room", "begin", "index", "submit", "lookup", "sender"]

    /// AA-G3: every malformation the tool's listed input schema implies (each required member missing, each member of
    /// the wrong type, each bounded string one character too long, each enum member a value it does not list, each
    /// patterned string malformed, an unknown member) is `invalid_argument` naming the member's path, the answer does
    /// not repeat the refused text, and no later step runs: no fact read, no body, no submission. The malformations start
    /// from the required members, and from them plus each optional member a rule fills, one at a time (some optional
    /// members exclude each other); each starting point passes step 6, so each refusal is the malformation's own.
    @Test(arguments: toolNames)
    func malformedArgumentsAreRefusedBeforeAnyLaterStep(tool: String) async throws {
        // Arrange
        let descriptor = try Self.descriptor(tool)
        let starts = try CatalogArguments.startingPoints(for: descriptor.inputSchema, tool: tool)
        var findings: [String] = []
        var made = 0

        // Act
        for start in starts {
            let (baseWorld, baseServer) = try Self.world(Self.alice(.readAndSend))
            let base = await baseServer.callTool(try CatalogArguments.call(tool, start), for: AccessWorld.peer())
            await baseWorld.finish()
            if base.errorCode == "invalid_argument" {
                findings.append("the starting point \(start.keys.map(\.rawValue)) is refused at \(String(describing: base.errorMember("path")))")
                continue
            }
            for malformation in CatalogMalformation.all(of: start, schema: descriptor.inputSchema) {
                made += 1
                let (world, server) = try Self.world(Self.alice(.readAndSend))
                let answer = await server.callTool(try CatalogArguments.call(tool, malformation.arguments), for: AccessWorld.peer())
                let later = Self.laterStepsRun(in: world)
                let submitted = Self.submissions(in: world)
                await world.finish()
                let text = String(describing: answer.body?.content ?? [])
                if answer.errorCode != "invalid_argument" || answer.errorMember("path") != .string(malformation.path) {
                    findings.append("\(malformation.name): \(answer.errorCode ?? "no error") at \(String(describing: answer.errorMember("path")))")
                }
                if let marker = malformation.marker, text.contains(marker) {
                    findings.append("\(malformation.name): the answer repeats the refused text")
                }
                if !later.isEmpty || submitted != 0 {
                    findings.append("\(malformation.name): later steps ran \(later), \(submitted) submissions")
                }
            }
        }

        // Assert
        #expect(made >= starts.count)
        #expect(findings == [])
    }

    /// AA-G5, the listing: a client approved Read Only lists exactly the tools whose base scope is Read Only; an
    /// unapproved client lists every tool in catalog order naming no account.
    @Test func listingShowsAReadOnlyClientItsReadToolsAndAnUnapprovedOneEveryToolNamingNoAccount() async throws {
        // Arrange
        let descriptors = try Self.catalog().descriptors
        let (readWorld, reader) = try Self.world(Self.alice(.read))
        let (unapprovedWorld, unapproved) = try Self.world(.notApproved(AccessWorld.client))

        // Act
        let readListing = try await CatalogArguments.listing(of: reader, peer: AccessWorld.peer()).map(\.name)
        let strangerListing = try await CatalogArguments.listing(of: unapproved, peer: AccessWorld.measuredPeer())
        await readWorld.finish()
        await unapprovedWorld.finish()
        let strangerText = strangerListing.map { String(decoding: $0.jsonValue.encoded(), as: UTF8.self) }.joined()

        // Assert
        #expect(readListing == descriptors.filter { $0.baseScope == .read }.map(\.name.rawValue))
        #expect(strangerListing.map(\.name) == descriptors.map(\.name.rawValue))
        #expect(!strangerText.contains(AccessWorld.alice.rawValue))
    }

    /// AA-G5, the call: a Read Only client's call of a tool whose base scope is above Read Only is `scope_insufficient`
    /// before any fact is read or anything is submitted; an unapproved client's call is `client_not_approved` twice,
    /// which writes one request row, and nothing later runs.
    @Test(arguments: toolNames)
    func scopeAndApprovalAreEnforcedBeforeAnyLaterStep(tool: String) async throws {
        // Arrange
        let descriptor = try Self.descriptor(tool)
        let arguments = try CatalogArguments.valid(for: descriptor.inputSchema, tool: tool)
        let (readWorld, reader) = try Self.world(Self.alice(.read))
        let (strangerWorld, stranger) = try Self.world(.notApproved(AccessWorld.client))

        // Act
        let read = await reader.callTool(try CatalogArguments.call(tool, arguments), for: AccessWorld.peer())
        let readLater = Self.laterStepsRun(in: readWorld)
        let first = await stranger.callTool(try CatalogArguments.call(tool, arguments), for: AccessWorld.measuredPeer())
        let second = await stranger.callTool(try CatalogArguments.call(tool, arguments), for: AccessWorld.measuredPeer())
        let rows = strangerWorld.requests.recorded.filter { if case .recorded = $0 { true } else { false } }.count
        let strangerLater = Self.laterStepsRun(in: strangerWorld)
        await readWorld.finish()
        await strangerWorld.finish()

        // Assert
        if descriptor.baseScope > .read {
            #expect(read.errorCode == "scope_insufficient")
            #expect(readLater == [])
        }
        #expect(first.errorCode == "client_not_approved")
        #expect(second.errorCode == "client_not_approved")
        #expect(rows == 1)
        #expect(strangerLater == [])
    }

    /// AA-G7: every call leaves exactly the activity the log promises: the call itself one row (a command, a failure or
    /// a refusal listed, a read that succeeded counted), the same call with an unknown member a listed
    /// `invalid_argument` failure naming no account, a Read Only client's call of a send tool a listed
    /// `scope_insufficient` refusal, an unapproved client's call a counted `client_not_approved` refusal; each with the
    /// tool's catalog name and the calling client, and no row holds any argument text.
    @Test(arguments: toolNames)
    func everyCallLeavesItsActivityAndNoArgumentText(tool: String) async throws {
        // Arrange
        let descriptor = try Self.descriptor(tool)
        let marker = "fabric-audit-marker"
        let arguments = try CatalogArguments.valid(for: descriptor.inputSchema, tool: tool, text: marker)
        var failing = arguments
        failing["fabric_unknown_member"] = .string(marker)
        let (world, server) = try Self.world(Self.alice(.readAndSend))
        let (readWorld, reader) = try Self.world(Self.alice(.read))
        let (strangerWorld, stranger) = try Self.world(.notApproved(AccessWorld.client))
        var findings: [String] = []

        // Act
        let own = await server.callTool(try CatalogArguments.call(tool, arguments), for: AccessWorld.peer())
        let ownRows = world.calls.recorded
        _ = await server.callTool(try CatalogArguments.call(tool, failing), for: AccessWorld.peer())
        let failureRows = Array(world.calls.recorded.dropFirst(ownRows.count))
        if descriptor.baseScope > .read {
            _ = await reader.callTool(try CatalogArguments.call(tool, arguments), for: AccessWorld.peer())
            findings += Self.rowFindings(tool, leg: "Read Only", rows: readWorld.calls.recorded, expected: (.listed, .refused(code: "scope_insufficient")))
        }
        _ = await stranger.callTool(try CatalogArguments.call(tool, arguments), for: AccessWorld.measuredPeer())
        let refusals = strangerWorld.calls.refusals.flatMap { $0 }
        let stored = [
            String(describing: ownRows), String(describing: failureRows), String(describing: readWorld.calls.recorded), String(describing: refusals),
            String(describing: strangerWorld.requests.recorded),
        ].joined()
        await world.finish()
        await readWorld.finish()
        await strangerWorld.finish()
        findings += Self.rowFindings(tool, leg: "own call", rows: ownRows, expected: Self.expectedOutcome(of: own, effect: descriptor.effect))
        findings += Self.rowFindings(tool, leg: "unknown member", rows: failureRows, expected: (.listed, .failed(code: "invalid_argument")))

        // Assert
        #expect(findings == [])
        #expect(failureRows.first?.facts.account == nil)
        #expect(refusals.map(\.tool.rawValue) == [tool])
        #expect(refusals.map(\.code) == ["client_not_approved"])
        #expect(strangerWorld.calls.recorded.isEmpty)
        #expect(!stored.contains(marker))
    }

    /// AA-G20, the listing: with alice's account granted and bob's (also on this Mac) not, the listing names bob nowhere.
    @Test func listingNamesNoUngrantedAccount() async throws {
        // Arrange
        let (world, server) = try Self.world(Self.alice(.readAndSend))

        // Act
        let listing = try await CatalogArguments.listing(of: server, peer: AccessWorld.peer())
        await world.finish()

        // Assert
        #expect(!listing.isEmpty)
        #expect(!listing.map { String(decoding: $0.jsonValue.encoded(), as: UTF8.self) }.joined().contains(AccessWorld.bob.rawValue))
    }

    /// AA-G20, the call: with alice's account granted and bob's (also on this Mac) not, the tool's own call names bob
    /// nowhere, and each account argument it takes (`account`, or `wait_for_events`' `accounts`) answers a call naming
    /// bob exactly as one naming an account nobody has, the two IDs aside: `account_not_found`, with nothing done on any
    /// account (no submission, no index row, no operation lookup).
    @Test(arguments: toolNames)
    func ungrantedAccountIsAnsweredExactlyAsAnUnknownOne(tool: String) async throws {
        // Arrange
        let descriptor = try Self.descriptor(tool)
        let ungranted = AccessWorld.bob.rawValue
        let unknown = "@nobody:example.org"
        let arguments = try CatalogArguments.valid(for: descriptor.inputSchema, tool: tool)
        let (ownWorld, ownServer) = try Self.world(Self.alice(.readAndSend))
        var findings: [String] = []

        // Act
        let own = await ownServer.callTool(try CatalogArguments.call(tool, arguments), for: AccessWorld.peer())
        await ownWorld.finish()
        for member in ["account", "accounts"] where CatalogArguments.property(member, of: descriptor.inputSchema) != nil {
            var answers: [String] = []
            var codes: [String] = []
            var acted: [Int] = []
            for account in [ungranted, unknown] {
                var named = arguments
                named[JSONKey(member)] = member == "accounts" ? .array([.string(account)]) : .string(account)
                let (world, server) = try Self.world(Self.alice(.readAndSend))
                let answer = await server.callTool(try CatalogArguments.call(tool, named), for: AccessWorld.peer())
                acted.append(Self.submissions(in: world) + world.trace.all.filter { $0.hasPrefix("index") || $0.hasPrefix("lookup") }.count)
                await world.finish()
                codes.append(answer.errorCode ?? "data")
                answers.append(String(describing: answer).replacing(ungranted, with: "<account>").replacing(unknown, with: "<account>"))
            }
            if codes != ["account_not_found", "account_not_found"] || answers[0] != answers[1] || acted != [0, 0] {
                findings.append("\(member): \(codes), acted \(acted); ungranted \(answers[0]); unknown \(answers[1])")
            }
        }

        // Assert
        #expect(!String(describing: own).contains(ungranted))
        #expect(findings == [])
    }

    /// AA-G18, the way back: a token is bound to its client by `AccessTokens`, which seals every cursor, media handle and
    /// confirmation (`PageTests`, `EventHubTests`, `ConfirmationTests`), and an operation handle by the gateway
    /// (`OperationToolTests`); what each tool declares is how its tokens go back. Every output member named `cursor`,
    /// or ending in `_cursor`, says "Pass as <input>", and that input is one of the tool's own.
    @Test(arguments: toolNames)
    func everyCursorTheToolAnswersSaysWhichOfItsInputsTakesItBack(tool: String) throws {
        // Arrange
        let descriptor = try Self.descriptor(tool)

        // Act
        let cursors = CatalogArguments.members(of: descriptor.outputSchema).filter { $0.name == "cursor" || $0.name.hasSuffix("_cursor") }
        let findings = cursors.compactMap { member -> String? in
            guard let description = member.description, let range = description.range(of: "Pass as ") else {
                return "\(member.name): its description names no input"
            }
            let input = description[range.upperBound...].prefix { $0.isLetter || $0 == "_" }
            return CatalogArguments.property(String(input), of: descriptor.inputSchema) == nil ? "\(member.name): \(input) is no input" : nil
        }

        // Assert
        #expect(findings == [])
    }

    /// The later steps a call ran in `world`, as its trace shows them.
    private static func laterStepsRun(in world: CommandWorld) -> [String] {
        world.trace.all.filter { entry in laterSteps.contains { entry.hasPrefix($0) } }
    }

    /// How many commands `world`'s accounts were handed.
    private static func submissions(in world: CommandWorld) -> Int {
        world.alice.submitted.count + world.aliceWork.submitted.count + world.bob.submitted.count
    }

    /// The row a call's own outcome must leave: a refusal or a failure listed with its code; a success listed for a
    /// command and counted for any other effect (a read that acted through a raised scope is listed, which a body over
    /// this world's empty stores never reaches); a step or a confirmation that asked the client listed as pending.
    private static func expectedOutcome(of outcome: CallOutcome, effect: ToolEffect) -> (ActivityCounting, ActivityOutcome) {
        if let code = outcome.errorCode {
            return (.listed, refusalCodes.contains(code) ? .refused(code: code) : .failed(code: code))
        }
        guard case .complete = outcome else {
            return (.listed, .pending)
        }
        switch effect {
        case .command:
            // A command's row follows its report: asked while the user's approval is awaited, in progress while queued,
            // running or waiting, Done only once it succeeded.
            if case .object(let approval)? = outcome.value(at: "approval"), approval["state"] == .string("waiting_for_approval") {
                return (.listed, .asked)
            }
            switch outcome.value(at: "state") {
            case .string("queued")?, .string("running")?, .string("waiting")?: return (.listed, .inProgress)
            default: return (.listed, .succeeded)
            }
        case .readsLocalState, .reads, .waits: return (.counted, .counted)
        }
    }

    /// The refusal codes of agent access 11: those the activity log lists as refused rather than failed.
    private static let refusalCodes: Set<String> = [
        "client_not_approved", "client_denied", "client_unidentifiable", "scope_insufficient", "rate_limited", "busy", "too_many_waits",
        "not_supported", "needs_full_account", "facts_unknown", "not_permitted_in_conversation", "file_not_allowed", "encrypted_conversations_excluded",
    ]

    /// What is wrong with the rows one leg left: not exactly one, or not the expected tool, client, counting and outcome.
    private static func rowFindings(_ tool: String, leg: String, rows: [CallActivity], expected: (ActivityCounting, ActivityOutcome)) -> [String] {
        guard rows.count == 1, let row = rows.first else {
            return ["\(tool), \(leg): \(rows.count) rows"]
        }
        guard row.tool.rawValue == tool, row.client == AccessWorld.client, row.counting == expected.0, row.outcome == expected.1 else {
            return ["\(tool), \(leg): \(row.tool.rawValue) \(row.counting) \(row.outcome), expected \(expected.0) \(expected.1)"]
        }
        return []
    }
}

/// Arguments for a tool's call built from its listed input schema alone, as a client that reads only the schema would
/// build them: each required member by its leaf's grammar, with identifiers of `AccessWorld`.
enum CatalogArguments {
    /// Why arguments could not be built.
    enum Failure: Error {
        /// The required member `member` of `tool` has a leaf no rule knows: a new leaf type needs its rule here.
        case noRule(tool: String, member: String)
        /// The input schema is not an object.
        case notAnObject(String)
    }

    /// A valid arguments object for `schema`: every required member, free text being `text`; `wait_seconds` and
    /// `timeout_seconds` 0 for a tool that takes them, so a command or a wait answers at once on the unmoved clock.
    static func valid(for schema: JSONValue, tool: String, text: String = "Plain words") throws -> JSONObject {
        guard case .object(let root) = schema else {
            throw Failure.notAnObject(tool)
        }
        var arguments = JSONObject()
        for member in required(root) {
            guard let leaf = property(member, of: schema), let value = value(for: leaf, text: text) else {
                throw Failure.noRule(tool: tool, member: member)
            }
            arguments[JSONKey(member)] = value
        }

        for timeout in ["wait_seconds", "timeout_seconds"] where property(timeout, of: schema) != nil {
            arguments[JSONKey(timeout)] = 0
        }
        return arguments
    }

    /// The arguments AA-G3 malforms: the required members alone, and with each optional member a rule fills added one
    /// at a time (`account` naming alice).
    static func startingPoints(for schema: JSONValue, tool: String) throws -> [JSONObject] {
        let base = try valid(for: schema, tool: tool)
        guard case .object(let root) = schema, case .object(let properties)? = root["properties"] else {
            return [base]
        }
        var starts = [base]
        for key in properties.keys where base[key] == nil {
            var start = base
            if key.rawValue == "account" {
                start[key] = .string(AccessWorld.alice.rawValue)
            } else if case .object(let leaf)? = properties[key], let value = value(for: leaf, text: "Plain words") {
                start[key] = value
            } else {
                continue
            }
            starts.append(start)
        }
        return starts
    }

    /// Every property of `schema` at any depth (through `properties`, `items` and `oneOf`/`anyOf` branches), with its
    /// description.
    static func members(of schema: JSONValue) -> [(name: String, description: String?)] {
        guard case .object(let node) = schema else {
            if case .array(let branches) = schema {
                return branches.flatMap { members(of: $0) }
            }
            return []
        }
        var found: [(name: String, description: String?)] = []
        if case .object(let properties)? = node["properties"] {
            for key in properties.keys {
                guard let child = properties[key] else {
                    continue
                }
                if case .object(let leaf) = child {
                    found.append((key.rawValue, string("description", of: leaf)))
                }
                found += members(of: child)
            }
        }
        for key in ["items", "oneOf", "anyOf", "allOf"] {
            if let child = node[JSONKey(key)] {
                found += members(of: child)
            }
        }
        if case .object(let definitions)? = node["$defs"] {
            for key in definitions.keys {
                if let child = definitions[key] {
                    found += members(of: child)
                }
            }
        }
        return found
    }

    /// The required members of an object schema.
    static func required(_ root: JSONObject) -> [String] {
        guard case .array(let names)? = root["required"] else {
            return []
        }
        return names.compactMap { if case .string(let name) = $0 { name } else { nil } }
    }

    /// The schema of member `name`, `nil` when the schema has none.
    static func property(_ name: String, of schema: JSONValue) -> JSONObject? {
        guard case .object(let root) = schema, case .object(let properties)? = root["properties"], case .object(let leaf)? = properties[JSONKey(name)] else {
            return nil
        }
        return leaf
    }

    /// A string member of a leaf schema.
    static func string(_ key: JSONKey, of leaf: JSONObject) -> String? {
        if case .string(let text)? = leaf[key] { text } else { nil }
    }

    /// The value of one leaf by its grammar, `nil` for a leaf with no rule.
    private static func value(for leaf: JSONObject, text: String) -> JSONValue? {
        if case .array(let choices)? = leaf["enum"], let first = choices.first {
            return first
        }
        switch string("type", of: leaf) {
        case "object":
            guard case .object(let properties)? = leaf["properties"], properties["base64"] != nil else {
                return nil
            }
            return ["base64": "aGVsbG8=", "name": "note.txt"]
        case "integer":
            if case .number(let minimum)? = leaf["minimum"] {
                return .number(minimum)
            }
            return 0
        case "boolean":
            return false
        case "string":
            return stringValue(format: string("format", of: leaf), pattern: string("pattern", of: leaf), description: string("description", of: leaf), text: text)
        default:
            return nil
        }
    }

    /// An identifier by its format or pattern, an opaque cursor by its description, free text otherwise.
    private static func stringValue(format: String?, pattern: String?, description: String?, text: String) -> JSONValue? {
        switch format {
        case "matrix-room-id", "matrix-room-id-or-alias": return .string(AccessWorld.room.rawValue)
        case "matrix-user-id": return .string(AccessWorld.bob.rawValue)
        case "matrix-event-id": return "$event:example.org"
        case "matrix-device-id": return "DEVICEID"
        case "matrix-room-alias": return "#design:example.org"
        case "matrix-server-name": return "example.org"
        case "matrix-mxc-uri": return "mxc://example.org/media"
        case nil: break
        default: return nil
        }
        switch pattern {
        case "^op_[A-Za-z0-9_-]{22}$": return .string("op_" + String(repeating: "A", count: 22))
        case "^[A-Za-z0-9_.-]{1,64}$": return "request-1"
        case "^[a-z][a-z0-9_]*$": return "kit_code"
        case let pattern? where pattern.hasPrefix("^#"): return "#design:example.org"
        case let pattern? where pattern.hasPrefix("^mxc://"): return "mxc://example.org/media"
        case nil: break
        default: return nil
        }
        if description?.contains("opaque cursor") == true {
            return "unknown-cursor"
        }
        return .string(text)
    }

    /// A modern `tools/call` of `tool` with `arguments`.
    static func call(_ tool: String, _ arguments: JSONObject) throws -> ToolCall {
        try AccessWorld.call(tool, String(decoding: JSONValue.object(arguments).encoded(), as: UTF8.self))
    }

    /// Every page of `server`'s listing for `peer`.
    static func listing(of server: AccessServer, peer: PeerContext) async throws -> [ToolDescriptor] {
        var tools: [ToolDescriptor] = []
        var cursor: String?
        repeat {
            let page = try await server.listTools(for: peer, page: ListPage(cursor: cursor))
            tools += page.tools
            cursor = page.next
        } while cursor != nil
        return tools
    }
}

/// One malformed arguments object derived from a valid one and the listed input schema (AA-G3), and the member path its
/// refusal must name.
struct CatalogMalformation {
    /// What was broken.
    let name: String
    /// The arguments sent.
    let arguments: JSONObject
    /// The JSON Pointer the refusal names.
    let path: String
    /// The refused text a string malformation carries, which the answer must not repeat.
    let marker: String?

    /// Every malformation of `arguments` (valid) that `schema` implies.
    static func all(of arguments: JSONObject, schema: JSONValue) -> [CatalogMalformation] {
        var made: [CatalogMalformation] = []
        guard case .object(let root) = schema else {
            return made
        }
        for name in CatalogArguments.required(root) where arguments[JSONKey(name)] != nil {
            var missing = arguments
            missing[JSONKey(name)] = nil
            made.append(CatalogMalformation(name: "\(name) missing", arguments: missing, path: "/\(name)", marker: nil))
        }
        for key in arguments.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            let name = key.rawValue
            guard let leaf = CatalogArguments.property(name, of: schema) else {
                continue
            }
            let type = CatalogArguments.string("type", of: leaf)
            var wrong = arguments
            wrong[key] = type == "string" ? .number(JSONNumber(Int64(7))) : .string("fabric-wrong-type-\(name)")
            made.append(
                CatalogMalformation(name: "\(name) of a wrong type", arguments: wrong, path: "/\(name)", marker: type == "string" ? nil : "fabric-wrong-type-\(name)"))
            if case .number(let maximum)? = leaf["maxLength"], let length = try? maximum.int64(), length < 100_000 {
                var long = arguments
                long[key] = .string(String(repeating: "q", count: Int(length) + 1))
                made.append(CatalogMalformation(name: "\(name) too long", arguments: long, path: "/\(name)", marker: nil))
            }
            if leaf["enum"] != nil {
                var unlisted = arguments
                unlisted[key] = .string("fabric-unlisted-\(name)")
                made.append(CatalogMalformation(name: "\(name) not listed", arguments: unlisted, path: "/\(name)", marker: "fabric-unlisted-\(name)"))
            } else if type == "string", CatalogArguments.string("pattern", of: leaf) != nil {
                var malformed = arguments
                malformed[key] = .string("fabric malformed ✗ \(name)")
                made.append(CatalogMalformation(name: "\(name) malformed", arguments: malformed, path: "/\(name)", marker: "fabric malformed ✗ \(name)"))
            }
        }
        var unknown = arguments
        unknown["fabric_unknown_member"] = 1
        made.append(CatalogMalformation(name: "an unknown member", arguments: unknown, path: "/fabric_unknown_member", marker: nil))
        return made
    }
}
