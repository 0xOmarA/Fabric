import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_raise` (agent access 7, 7.5) through the production composition serving the fixture catalog: a Read Only
/// tool whose `act` raises it to Read and Send in `converse`. A read-only grant calling with `act` is refused
/// `scope_insufficient` before its body runs and nothing reaches alice's inbox; a read-and-send grant's call submits one
/// fixture run; the misclassed kick is refused `internal_fault` with no inbox row, no step and nothing at the server,
/// whatever the grant consents to; and both grants list the tool.
@Suite(.scratchDirectory)
struct FixtureRaiseToolTests {
    /// A read-only client's `act: true` is `scope_insufficient`; no fixture run reaches alice's store.
    @Test func readOnlyGrantActingIsScopeInsufficientWithNothingInTheInbox() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)

            // Act
            let answer = ToolCallAnswer(try await client.callTool("fixture_raise", arguments: ["act": true]))
            try await kit.settle()
            let live = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(answer == ToolCallAnswer(isError: true, leadingCode: "scope_insufficient"))
            #expect(live == [])
        }
    }

    /// A read-and-send client's `act: true` answers `acted` and submits one fixture run of one step, which alice's store
    /// holds as one live operation of the tool.
    @Test func readAndSendGrantSubmitsOnce() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)

            // Act
            let answer = try await client.callTool("fixture_raise", arguments: ["act": true])
            try await kit.settle()
            let live = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try answer.member("structured").decode(Bool.self, at: "acted"))
            #expect(live == ["fixture_raise"])
        }
    }

    /// The misclassed kick, under a read-and-send grant and again once Review consented to every class it admits, is
    /// `internal_fault`; no operation reaches alice's store, no step is posted and no state-changing request leaves.
    @Test func misclassedRaiseIsRefusedWithNothingStoredWhateverTheGrant() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let mark = try await kit.requestMark()

            // Act
            let plain = ToolCallAnswer(try await client.callTool("fixture_raise", arguments: ["act": true, "misclassed": true]))
            try await client.disconnect()
            await client.stop()
            try await kit.reviewLastClient()
            let reviewed = try await kit.connect(as: kit.lastApprovedIdentity)
            let consented = ToolCallAnswer(try await reviewed.callTool("fixture_raise", arguments: ["act": true, "misclassed": true]))
            try await kit.settle()
            let live = try await kit.agentOperationTools()
            let steps = try kit.postedSteps()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await reviewed.disconnect()
            await reviewed.stop()

            // Assert
            #expect(plain == ToolCallAnswer(isError: true, leadingCode: "internal_fault"))
            #expect(consented == ToolCallAnswer(isError: true, leadingCode: "internal_fault"))
            #expect(live == [])
            #expect(steps == [])
            #expect(requests == [])
        }
    }

    /// A read-only and a read-and-send client both list the tool, whose base scope is Read Only.
    @Test func bothGrantsListTheTool() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let reader = try await kit.client(.read)
            let writer = try await kit.client(.readAndSend)

            // Act
            let read = try await reader.listTools()
            let written = try await writer.listTools()
            try await reader.disconnect()
            await reader.stop()
            try await writer.disconnect()
            await writer.stop()

            // Assert
            #expect(read.contains("fixture_raise"))
            #expect(written.contains("fixture_raise"))
        }
    }
}

/// What the generic tests need to call `fixture_raise` (agent access 17.4): a call that acts, submitting one fixture
/// run, which sends nothing to the server.
extension FixtureRaiseToolTests: ToolCaseProvider {
    /// The case.
    static let toolCase = ToolCase("fixture_raise", arguments: ["act": .literal(true)])
}
