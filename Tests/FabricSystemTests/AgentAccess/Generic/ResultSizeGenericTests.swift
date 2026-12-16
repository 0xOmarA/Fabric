import FabricAgentAccess
import FabricAgentAccessFixtures
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// AA-G15's leg over `LargeAccount` (agent access 7.1, 17.5): the seeded account of 3,000 rooms, 200 of them encrypted
/// with 300 members, on a tuwunel of the rig's own (`OwnedServerProcessRig`, since the farm shares no prebuilt
/// account). The test holds one of the generic cases' slots while it runs, as the generated suites' cases do.
@Suite(.scratchDirectory, .genericCaseSlot)
struct ResultSizeGenericTests {
    /// The agent host serves the fixture catalog and owns the large account; a client approved through an app host
    /// launched only to write the grant (its runtime held, so it never takes the account over) calls every registered
    /// case whose arguments need no role of the standard world, with each `limit` at its largest. Every text block of
    /// every answer stays under 48,000 characters, no tool answers `result_too_large`, and each paged tool over this
    /// Mac's own conversations (the store's, not the server's) returns `next_cursor`, since 3,000 rooms fill more than
    /// one page.
    @Test(arguments: [MCPClientEra.modern, .legacy])
    func largeAccountResultsStayUnderTheBudget(era: MCPClientEra) async throws {
        try GenericCaseSlots.required()
        let large = try await LargeAccount.prepare(suite: "system")
        try await OwnedServerProcessRig.with(variant: large.variant) { rig in
            // Arrange
            let client = try await LargeAccountAccess.approvedClient(on: rig, account: large.manifest.main, era: era)
            let listing = try await client.listing()
            let cases = try LargeAccountAccess.runnable(GenericCases.all, in: listing)
            let paged = try LargeAccountAccess.conversationPages()

            // Act
            var findings: [String: [ResultSizeFinding]] = [:]
            for (toolCase, arguments) in cases {
                let answer = try await client.callTool(toolCase.tool, arguments: arguments)
                let found = ResultSizeOracle.findings(of: answer, requiring: paged.contains(toolCase.tool) ? ["next_cursor"] : [])
                if !found.isEmpty {
                    findings[toolCase.testDescription] = found
                }
            }
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(cases.map(\.0.tool).contains("list_conversations"))
            #expect(findings == [:])
        }
    }
}

/// Agent access on the large account, without the standard world (AA-G15's `LargeAccount` leg).
enum LargeAccountAccess {
    /// The client identity the leg approves.
    static let identity = "claude-test"

    /// Turns agent access on, signs `account` in through an agent host serving the fixture catalog, which owns it and
    /// catches up; the client's first call records its request and is refused; an app host whose runtime is held
    /// approves it at Read and Send through the app's writer and quits; the client connects again.
    static func approvedClient(on rig: OwnedServerProcessRig, account: TestAccount, era: MCPClientEra) async throws -> MCPClientPeer {
        let preferences = try await DevicePreferences.open(FabricPaths(root: rig.root), profile: .host, signals: LocalOnlySignals())
        try await preferences.setAgentAccess(.on)
        let agent = try await rig.launch(.agent, arguments: ServedCatalog.withFixtures.arguments)
        let signedIn = try await rig.signIn(account, through: agent)
        _ = try await agent.waitForOwning(signedIn.key)
        try await rig.settle()
        let port = try await AccessServerStart.of(agent).port
        let host = try HostBinary.built.url()
        let requester = try await MCPClientPeer.start()
        try await requester.connect(.relay(host: host, port: port, identity: identity), era: era)
        let refused = ToolCallAnswer(try await requester.callTool("get_operation", arguments: ["operation": "op_AAAAAAAAAAAAAAAAAAAAAA"]))
        try await requester.disconnect()
        await requester.stop()
        guard refused == ToolCallAnswer(isError: true, leadingCode: "client_not_approved") else {
            throw MCPScenarioFailure.firstCallNotRefused(refused.leadingCode)
        }
        try await rig.settle()
        let app = try await rig.launch(.app, arguments: ["--runtime", "held"])
        _ = try await app.command("approveAgentClient", ["client": .string(identity), "scope": .string(GrantScope.readAndSend.rawValue)])
        try await app.quit()
        try await rig.settle()
        let client = try await MCPClientPeer.start()
        try await client.connect(.relay(host: host, port: port, identity: identity), era: era)
        return client
    }

    /// The registered cases whose arguments need no role of the standard world and no setup, each with its arguments:
    /// its registered literals, each required member it leaves out synthesised by a literal rule or a fresh request ID,
    /// `wait_seconds` 0, and `limit` at its largest. A case needing anything else is left out.
    static func runnable(_ cases: [ToolCase], in listing: JSONView) throws -> [(ToolCase, JSONObject)] {
        var runnable: [(ToolCase, JSONObject)] = []
        for (index, toolCase) in cases.enumerated() where toolCase.setup == nil {
            guard let tool = try? ListedTool.named(toolCase.tool, in: listing), let arguments = arguments(of: toolCase, for: tool, request: index) else {
                continue
            }
            runnable.append((toolCase, arguments))
        }
        return runnable
    }

    /// The case's arguments, `nil` when one needs a world role; an event cursor is left out, as a bind without its
    /// caller leaves it, so a wait reads from now.
    private static func arguments(of toolCase: ToolCase, for tool: ListedTool, request: Int) -> JSONObject? {
        var arguments = JSONObject()
        for (name, argument) in toolCase.arguments where argument != .eventCursorBeforeSetup {
            guard case .literal(let value) = argument else {
                return nil
            }
            arguments[JSONKey(name)] = value
        }
        for name in tool.required where arguments[JSONKey(name)] == nil {
            switch try? ArgumentSynthesis.rule(for: name, of: tool) {
            case .literal(let value)?: arguments[JSONKey(name)] = value
            case .requestID?: arguments[JSONKey(name)] = .string("kit-request-large-\(request)")
            default: return nil
            }
        }
        if tool.properties["wait_seconds"] != nil {
            arguments["wait_seconds"] = 0
        }
        if let limit = tool.properties["limit"], let largest = try? limit.decode(Int64.self, at: "maximum") {
            arguments["limit"] = .number(JSONNumber(largest))
        }
        return arguments
    }

    /// The catalog's paged tools over this Mac's own conversations: each reads conversations from the store (effect
    /// `reads`, latency `storeRead`) and its output has `next_cursor`.
    static func conversationPages() throws -> Set<String> {
        let catalog = try AccessCatalog(entries: AccessCatalog.productionEntries + FixtureCatalog.entries)
        return Set(
            catalog.descriptors.filter { descriptor in
                guard descriptor.effect == .reads, descriptor.latency == .storeRead, case .object(let schema) = descriptor.outputSchema,
                    case .object(let properties)? = schema["properties"]
                else {
                    return false
                }
                return properties["next_cursor"] != nil
            }.map(\.name.rawValue))
    }
}
