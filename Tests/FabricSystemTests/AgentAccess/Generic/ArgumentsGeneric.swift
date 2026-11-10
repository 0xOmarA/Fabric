import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import Testing

/// AA-G3 `malformedArgumentsAreRefusedWithoutEffect` and AA-G5 `scopeIsEnforcedInEveryLayer` (agent access 17.5): the
/// bodies `scripts/generate-tool-case-index.sh` runs in `Generic/Generated/ArgumentsGeneric/`, one suite per scenario
/// file whose tests take that file's cases in both eras, on the fixture host. Each malformation is derived from the
/// tool's listed input schema and the case's bound arguments, so a new tool gets its malformations with no test edit.
///
/// Every function here takes `toolCase` and `era` first and becomes one generated test of each suite; `test` and
/// `file` default to the generated test's, which names its tenant and its rig report. Each call builds its own
/// `ProcessRig`, scratch scope (the generated suite's `.scratchDirectory`) and `ServerFarm` tenant, so the generated
/// suites run side by side without `.serialized`; each case holds one of the generic cases' slots while it runs (the
/// generated suite's `.genericCaseSlot`, its reason at `GenericCaseSlots`).
enum ArgumentsGeneric {
    /// Each required member missing, each bound member of a wrong type, an unknown member, each bounded string one
    /// character too long, each enum member a value it does not list and each patterned identifier malformed: every one
    /// is `invalid_argument` naming the member's path, the refused text is not in the answer, nothing is sent, and nio's
    /// bob, syncing before and after the calls, receives nothing: no room event, invitation or to-device message. The
    /// rate bucket of the tool's class is taken before the arguments are decoded (5.9 steps 5 and 6), so the calls go
    /// out from a fresh approved client every `Malformation.callsPerClient` calls, within every class's burst.
    static func malformedArgumentsAreRefusedWithoutEffect(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()
        try await MCPScenario.with(catalog: .withFixtures, test: test, file: file) { kit in
            // Arrange
            let lister = try await kit.client(.readAndSend, era: era)
            let tool = try ListedTool.named(toolCase.tool, in: try await lister.listing())
            try await lister.disconnect()
            await lister.stop()
            let bound = try await kit.bind(toolCase, for: tool)
            let malformations = Malformation.all(of: bound.arguments, for: tool)
            let mark = try await kit.requestMark()
            let nio = try await kit.nioMark()

            // Act
            var answers: [String: MalformedAnswer] = [:]
            for batch in stride(from: 0, to: malformations.count, by: Malformation.callsPerClient) {
                let client = try await kit.client(.readAndSend, era: era)
                for malformation in malformations[batch..<min(batch + Malformation.callsPerClient, malformations.count)] {
                    answers[malformation.name] = MalformedAnswer(
                        try await client.callTool(tool.name, arguments: malformation.arguments), refused: malformation.marker)
                }
                try await client.disconnect()
                await client.stop()
            }
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            let received = try await kit.nioNews(since: nio)

            // Assert
            #expect(!malformations.isEmpty)
            #expect(answers == Dictionary(uniqueKeysWithValues: malformations.map { ($0.name, MalformedAnswer(refusedAt: $0.path)) }))
            #expect(requests == [])
            #expect(received == [])
        }
    }

    /// A client approved Read Only lists only the tools whose base scope is Read Only and is refused a send tool with
    /// `scope_insufficient`; an unapproved client is refused every tool with `client_not_approved`, twice, which leaves
    /// one request row of it, and lists every tool of the catalog in catalog order with no account named, as the
    /// listing before approval is the same whatever accounts this Mac holds (4.4 step 6); nothing is sent.
    static func scopeIsEnforcedInEveryLayer(
        toolCase: ToolCase, era: MCPClientEra, test: String = #function, file: String = #fileID
    ) async throws {
        try GenericCaseSlots.required()
        try await MCPScenario.with(catalog: .withFixtures, test: test, file: file) { kit in
            // Arrange
            let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)
            let sends = try #require(catalog.descriptors.first { $0.name.rawValue == toolCase.tool }).baseScope > .read
            let writer = try await kit.client(.readAndSend, era: era)
            let tool = try ListedTool.named(toolCase.tool, in: try await writer.listing())
            let bound = try await kit.bind(toolCase, for: tool)
            try await writer.disconnect()
            await writer.stop()
            let reader = try await kit.client(.read, era: era)
            let mark = try await kit.requestMark()

            // Act
            let readListing = try await reader.listTools()
            let readAnswer = ToolCallAnswer(try await reader.callTool(tool.name, arguments: bound.arguments))
            try await reader.disconnect()
            await reader.stop()
            let stranger = try await kit.connect(as: Self.stranger, era: era)
            let strangerListing = try await stranger.listing()
            let strangerAnswers = [
                ToolCallAnswer(try await stranger.callTool(tool.name, arguments: bound.arguments)),
                ToolCallAnswer(try await stranger.callTool(tool.name, arguments: bound.arguments)),
            ]
            try await stranger.disconnect()
            await stranger.stop()
            try await kit.settle()
            let requests = try await kit.stateChangingRequests(since: mark)
            let strangerRows = try await kit.requestRows(named: Self.stranger)

            // Assert
            #expect(readListing.contains(tool.name) == !sends)
            if sends {
                #expect(readAnswer == ToolCallAnswer(isError: true, leadingCode: "scope_insufficient"))
            }
            #expect(strangerAnswers == Array(repeating: ToolCallAnswer(isError: true, leadingCode: "client_not_approved"), count: 2))
            #expect(strangerRows == 1)
            #expect(try strangerListing.decode([String].self, at: "tools") == catalog.descriptors.map(\.name.rawValue))
            #expect(try strangerListing.decode([String].self, at: "raw").allSatisfy { !$0.contains(kit.world.alice.user.userID.rawValue) })
            #expect(requests == [])
        }
    }

    /// The identity of AA-G5's unapproved client.
    private static let stranger = "stranger"
}

/// One malformed arguments object (AA-G3) and the member path its refusal must name.
struct Malformation: Sendable {
    /// How many malformed calls one client makes: fewer than the smallest burst of a class taken before decoding
    /// (`membership`, `roomSettings` and `profile`, 5; 12.1).
    static let callsPerClient = 4

    /// What was broken, for the report.
    let name: String
    /// The arguments sent.
    let arguments: JSONObject
    /// The JSON pointer the refusal names.
    let path: String
    /// The refused text a string malformation carries, which the answer must not repeat; `nil` for a value that is
    /// not text.
    let marker: String?

    /// Every malformation of `arguments` (a valid call) that `tool`'s listed schema implies.
    static func all(of arguments: JSONObject, for tool: ListedTool) -> [Malformation] {
        var made: [Malformation] = []
        for name in tool.required where arguments[JSONKey(name)] != nil {
            var missing = arguments
            missing[JSONKey(name)] = nil
            made.append(Malformation(name: "\(name) missing", arguments: missing, path: "/\(name)", marker: nil))
        }
        for name in tool.properties.keys.sorted() where arguments[JSONKey(name)] != nil {
            guard let schema = tool.properties[name] else {
                continue
            }
            let type = try? schema.decode(String.self, at: "type")
            var wrong = arguments
            wrong[JSONKey(name)] = type == "string" ? .number(JSONNumber(Int64(7))) : .string("fabric-wrong-type-\(name)")
            made.append(Malformation(name: "\(name) of a wrong type", arguments: wrong, path: "/\(name)", marker: type == "string" ? nil : "fabric-wrong-type-\(name)"))
            if let maximum = try? schema.decode(Int.self, at: "maxLength"), maximum < 100_000 {
                var long = arguments
                long[JSONKey(name)] = .string(String(repeating: "q", count: maximum + 1))
                made.append(Malformation(name: "\(name) too long", arguments: long, path: "/\(name)", marker: nil))
            }
            if (try? schema.decode([String].self, at: "enum")) != nil {
                var unlisted = arguments
                unlisted[JSONKey(name)] = .string("fabric-unlisted-\(name)")
                made.append(Malformation(name: "\(name) not listed", arguments: unlisted, path: "/\(name)", marker: "fabric-unlisted-\(name)"))
            } else if type == "string", (try? schema.decode(String.self, at: "pattern")) != nil {
                var malformed = arguments
                malformed[JSONKey(name)] = .string("fabric-malformed-\(name)")
                made.append(Malformation(name: "\(name) malformed", arguments: malformed, path: "/\(name)", marker: "fabric-malformed-\(name)"))
            }
        }
        var unknown = arguments
        unknown["fabric_unknown_member"] = 1
        made.append(Malformation(name: "an unknown member", arguments: unknown, path: "/fabric_unknown_member", marker: nil))
        return made
    }
}

/// How a malformed call was answered: refused as `invalid_argument` at a path, and whether the answer repeated the
/// refused text.
struct MalformedAnswer: Sendable, Equatable, CustomStringConvertible {
    /// The error code, `nil` when the call was not refused.
    let code: String?
    /// The path the refusal names.
    let path: String?
    /// Whether the answer's text holds the refused value.
    let repeatsRefusedText: Bool

    /// The answer a malformation at `path` must get.
    init(refusedAt path: String) {
        code = "invalid_argument"
        self.path = path
        repeatsRefusedText = false
    }

    /// The answer of the SDK's `call_tool` result, `refused` being the malformation's own text.
    init(_ result: JSONView, refused: String?) {
        let error = try? result.member("meta").member("app.fabric/error")
        code = (try? result.decode(Bool.self, at: "is_error")) == true ? try? error?.decode(String.self, at: "code") : nil
        path = try? error?.decode(String.self, at: "path")
        let text = ((try? result.member("content").elements()) ?? []).compactMap { try? $0.decode(String.self, at: "text") }.joined()
        repeatsRefusedText = refused.map { text.contains($0) } ?? false
    }

    /// The answer as a failure shows it.
    var description: String {
        "\(code ?? "no error") at \(path ?? "-")\(repeatsRefusedText ? ", repeating the refused text" : "")"
    }
}
