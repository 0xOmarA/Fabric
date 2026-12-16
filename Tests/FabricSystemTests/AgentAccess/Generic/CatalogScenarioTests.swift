import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// Exercise each scenario with both the negotiated protocol and the older handshake.
/// Each case holds a separate world while it runs, subject to the shared server's concurrency limit.
@Suite(.scratchDirectory, .genericCaseSlot)
struct CatalogScenarioTests {
    /// The case's call does what its listed hints say.
    @Test(arguments: GenericCases.all, [MCPClientEra.modern, .legacy])
    static func annotationsTellTheTruth(toolCase: ToolCase, era: MCPClientEra) async throws {
        try await GenericWorlds.with(toolCase) { kit in
            let client = try await kit.client(.readAndSend, era: era, asks: .nothing)

            let findings = try await kit.annotationFindings(of: toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            #expect(findings == [])
            return findings.isEmpty
        }
    }

    /// The case's schemas are valid, follow 5.2 and are honoured by its arguments and its answer.
    @Test(arguments: GenericCases.all, [MCPClientEra.modern, .legacy])
    static func schemasAreValidAndHonoured(toolCase: ToolCase, era: MCPClientEra) async throws {
        try await GenericWorlds.with(toolCase) { kit in
            let findings = try await SchemasGeneric.schemaFindings(of: toolCase, era: era, in: kit)

            #expect(findings == [])
            return findings.isEmpty
        }
    }

    /// The case's operations, while the app owns alice's account, read by the agent host.
    @Test(arguments: GenericCases.all, [MCPClientEra.modern, .legacy])
    static func operationStatusMatchesTheIntentWhileTheAppOwns(toolCase: ToolCase, era: MCPClientEra) async throws {
        try await matches(toolCase: toolCase, era: era, owner: .app, test: #function)
    }

    /// The case's operations, while the agent host owns alice's account, read by an agent host that stands by.
    @Test(arguments: GenericCases.all, [MCPClientEra.modern, .legacy])
    static func operationStatusMatchesTheIntentWhileTheAgentOwns(toolCase: ToolCase, era: MCPClientEra) async throws {
        try await matches(toolCase: toolCase, era: era, owner: .agent, test: #function)
    }

    /// AA-G23 for one case, era and owner.
    private static func matches(toolCase: ToolCase, era: MCPClientEra, owner: MCPOwner, test: String) async throws {
        let catalogSubmits = try OperationStatusCases.submitsACommand(toolCase.tool)
        let raisedFixture = toolCase.tool == "fixture_raise" && toolCase.arguments["act"] == .literal(true)
        try await GenericWorlds.with(toolCase, owner: owner, test: test) { kit in
            let client = try await kit.client(.readAndSend, era: era, asks: .nothing)

            let run = try await kit.operationStatusRun(of: toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            let expectedCommands: Bool
            if raisedFixture {
                expectedCommands = run.commandIDs.count == 1 && run.readings.last?.commands.first?.kind == "fixture.access.step"
            } else {
                expectedCommands = catalogSubmits || run.commandIDs.isEmpty
            }
            #expect(expectedCommands, "\(toolCase.testDescription) produced commands \(run.commandIDs)")
            #expect(run.findings == [])
            #expect(kit.owner == owner)
            return expectedCommands && run.findings.isEmpty && kit.owner == owner
        }
    }

    /// The case's answer over the long-message room stays under the result budget and keeps its cursors.
    @Test(arguments: GenericCases.all, [MCPClientEra.modern, .legacy])
    static func resultsStayUnderTheBudget(toolCase: ToolCase, era: MCPClientEra) async throws {
        try await GenericWorlds.with(toolCase, world: [.longMessageRoom]) { kit in
            let client = try await kit.client(.readAndSend, era: era, asks: .nothing)

            let findings = try await kit.resultSizeFindings(of: toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            #expect(findings == [])
            return findings.isEmpty
        }
    }

    /// The case's call leaves the markers only in data fields.
    @Test(arguments: GenericCases.all, [MCPClientEra.modern, .legacy])
    static func untrustedTextStaysInDataFields(toolCase: ToolCase, era: MCPClientEra) async throws {
        try await GenericWorlds.with(toolCase, world: [.untrustedMarkers]) { kit in
            let client = try await kit.client(.readAndSend, era: era, asks: .nothing)

            let reading = try await kit.untrustedTextReading(of: toolCase, client: client)
            try await client.disconnect()
            await client.stop()

            #expect(reading.findings == [])
            #expect(!reading.readNoMarker, "the answer lists untrusted text, yet no marker reached it")
            // A command may overwrite the world's marked state (`set_display_name` replaces alice's marked name), which
            // a later case's read must still find, so its world is retired rather than leased again.
            let changesState = try OperationStatusCases.submitsACommand(toolCase.tool)
            return reading.findings.isEmpty && !reading.readNoMarker && !changesState
        }
    }
}
