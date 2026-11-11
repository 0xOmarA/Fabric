import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_long` (agent access 7, 7.3) through the production composition serving the fixture catalog: an in-call long
/// operation whose body holds its steps on the agent host's manual clock. A call with a progress token gets progress 0
/// as its body starts (which tells the test the call arrived, so moving the clock reaches its first step), then one
/// strictly increasing `notifications/progress` per step as the test moves the clock, then its result; a call the
/// client cancels stops within the step it was in, so moving the clock past its remaining steps writes no more progress
/// for it.
@Suite(.scratchDirectory)
struct FixtureLongToolTests {
    /// Three steps of 900 ms: each step's length on the clock writes the next progress value, and the result counts
    /// three steps after progress 0, 1, 2 and 3.
    @Test func progressIncreasesWithEachStepOnTheInjectedClock() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)
            let call = try await client.startCall("fixture_long", arguments: ["steps": 3, "step_ms": 900])
            _ = try await call.progress(atLeast: 1)
            try await kit.settle()

            // Act
            var seen: [[Int64]] = []
            for count in 2...4 {
                try await kit.rig.advance(by: .milliseconds(900))
                try await kit.settle()
                seen.append(try await call.progress(atLeast: count))
            }
            let result = try await call.finish()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(seen == [[0, 1], [0, 1, 2], [0, 1, 2, 3]])
            #expect(try result.decode(Bool.self, at: "is_error") == false)
            #expect(try result.member("structured").decode(Int64.self, at: "steps") == 3)
            #expect(try result.decode([Int64].self, at: "progress") == [0, 1, 2, 3])
        }
    }

    /// A call of six steps is cancelled after its second step; moving the clock past four more steps writes no more
    /// progress for it. Two later calls on the same connection order the test against the server: the connection
    /// handles its lines in order and a cancel as it reads it, so the first call's answer shows the cancel was handled
    /// before the clock moves (the relay forwards the cancel on its own schedule), and the second's answer comes after
    /// anything the server wrote before it.
    @Test func cancelledCallStopsWithinOneStep() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)
            let call = try await client.startCall("fixture_long", arguments: ["steps": 6, "step_ms": 900])
            _ = try await call.progress(atLeast: 1)
            try await kit.settle()
            for _ in 1...2 {
                try await kit.rig.advance(by: .milliseconds(900))
                try await kit.settle()
            }
            let before = try await call.progress(atLeast: 3)

            // Act
            try await call.cancel()
            let handled = ToolCallAnswer(try await client.callTool("fixture_long", arguments: ["steps": 1, "step_ms": 0]))
            try await kit.settle()
            for _ in 1...4 {
                try await kit.rig.advance(by: .milliseconds(900))
                try await kit.settle()
            }
            let later = ToolCallAnswer(try await client.callTool("fixture_long", arguments: ["steps": 1, "step_ms": 0]))
            let after = try await call.progress()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(before == [0, 1, 2])
            #expect(handled == ToolCallAnswer(isError: false, leadingCode: ""))
            #expect(later == ToolCallAnswer(isError: false, leadingCode: ""))
            #expect(after == [0, 1, 2])
        }
    }
}

/// What the generic tests need to call `fixture_long` (agent access 17.4): steps of no length, so the call answers
/// without the clock moving.
extension FixtureLongToolTests: ToolCaseProvider {
    /// The case.
    static let toolCase = ToolCase("fixture_long", arguments: ["steps": .literal(2), "step_ms": .literal(0)])
}
