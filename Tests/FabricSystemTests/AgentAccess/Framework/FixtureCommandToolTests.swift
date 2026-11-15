import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_command` (agent access 7, 7.2, 7.3) through the production composition serving the fixture catalog, with
/// every host registering the fixture kinds (`--registrations fixtures`): a durable command over `fixture.access.step`,
/// whose run holds steps of 200 ms on the hosts' manual clocks. The handle returns before the run completes and the
/// state moves `queued`, `running` with the held steps as progress, and `succeeded` as the test advances the clock; a run
/// interrupted by its owner quitting completes once under the next owner; a repeated `client_request_id` names one
/// intent; another client's handle is `operation_not_found`; the outcome is rebuilt from committed data from a second
/// connection, after an agent restart and with `agent.sqlite` recreated; `fail_with` ends the run with a shared reason or
/// the kind's `fixture_refused`; and `cancel_operation` withdraws a held run through the kind's cancel rule.
@Suite(.scratchDirectory)
struct FixtureCommandToolTests {
    /// The call answers `queued` at once; once imported the run reads `running` with none of its two steps held, then
    /// one, then `succeeded` with its label and two steps, each only after the test moved the clock a step's length.
    @Test func runMovesQueuedRunningSucceededOnTheInjectedClock() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)

            // Act
            let started = try await FixtureCommandRun.start(client, holdSteps: 2, label: "nightly")
            try await kit.settle()
            let unheld = try await started.read(through: client)
            try await FixtureCommandRun.holdOneStep(kit)
            let halfway = try await started.read(through: client)
            try await FixtureCommandRun.holdOneStep(kit)
            let finished = try await started.read(through: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try started.report.decode(String.self, at: "state") == "queued")
            #expect(try FixtureCommandRun.progress(of: unheld) == "running 0/2")
            #expect(try FixtureCommandRun.progress(of: halfway) == "running 1/2")
            #expect(try FixtureCommandRun.outcome(of: finished) == "succeeded nightly 2")
        }
    }

    /// Under the agent, with the app closed, the agent quits after the first of three steps and a new agent process
    /// takes the run over: it keeps the step it recorded, holds the interrupted step again, and succeeds after exactly
    /// two more steps with three held, once.
    @Test func agentQuitMidRunCompletesItOnceAfterItsRestart() async throws {
        try await MCPScenario.with(owner: .agent, catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let started = try await FixtureCommandRun.start(client, holdSteps: 3, label: "restarted")
            try await kit.settle()
            try await FixtureCommandRun.holdOneStep(kit)
            try await client.disconnect()
            await client.stop()

            // Act
            try await kit.restartAgentAlone()
            let again = try await kit.connect(as: kit.lastApprovedIdentity)
            let resumed = try await started.read(through: again)
            try await FixtureCommandRun.holdOneStep(kit)
            let second = try await started.read(through: again)
            try await FixtureCommandRun.holdOneStep(kit)
            let finished = try await started.read(through: again)
            let live = try await kit.agentOperationTools()
            try await again.disconnect()
            await again.stop()

            // Assert
            #expect(try FixtureCommandRun.progress(of: resumed) == "running 1/3")
            #expect(try FixtureCommandRun.progress(of: second) == "running 2/3")
            #expect(try FixtureCommandRun.outcome(of: finished) == "succeeded restarted 3")
            #expect(live == [])
        }
    }

    /// Under the app, the app quits after the first of three steps; the agent, which the running operation demands the
    /// account for, takes the run over and finishes it.
    @Test func appQuitMidRunLetsTheAgentFinishIt() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let started = try await FixtureCommandRun.start(client, holdSteps: 3, label: "handed_over")
            try await kit.settle()
            try await FixtureCommandRun.holdOneStep(kit)

            // Act
            try await kit.quitApp()
            let handedOver = try await started.read(through: client)
            try await FixtureCommandRun.holdOneStep(kit)
            try await FixtureCommandRun.holdOneStep(kit)
            let finished = try await started.read(through: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try FixtureCommandRun.progress(of: handedOver) == "running 1/3")
            #expect(try FixtureCommandRun.outcome(of: finished) == "succeeded handed_over 3")
        }
    }

    /// Two calls with one `client_request_id` and the same arguments answer one handle, and one run of the tool is live.
    @Test func repeatedClientRequestIdGivesOneIntent() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)

            // Act
            let first = try await FixtureCommandRun.start(client, holdSteps: 2, label: "once", requestID: "run-1")
            try await kit.settle()
            let second = try await FixtureCommandRun.start(client, holdSteps: 2, label: "once", requestID: "run-1")
            try await kit.settle()
            let live = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(first.operation == second.operation)
            #expect(live == ["fixture_command"])
        }
    }

    /// Another approved client reading or cancelling the first client's handle is answered `operation_not_found`, while
    /// the first client reads its run.
    @Test func anotherClientsHandleIsNotFound() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let owner = try await kit.client(.readAndSend)
            let other = try await kit.client(.readAndSend)
            let started = try await FixtureCommandRun.start(owner, holdSteps: 2, label: "mine")
            try await kit.settle()

            // Act
            let own = ToolCallAnswer(try await owner.callTool("get_operation", arguments: ["operation": .string(started.operation)]))
            let read = ToolCallAnswer(try await other.callTool("get_operation", arguments: ["operation": .string(started.operation)]))
            let cancelled = ToolCallAnswer(try await other.callTool("cancel_operation", arguments: ["operation": .string(started.operation)]))
            try await owner.disconnect()
            await owner.stop()
            try await other.disconnect()
            await other.stop()

            // Assert
            #expect(own == ToolCallAnswer(isError: false, leadingCode: ""))
            #expect(read == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
            #expect(cancelled == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
        }
    }

    /// A finished run's outcome is read the same from a second connection of the client, after the app closed and the
    /// agent process was replaced, and after it was replaced again with `agent.sqlite` removed: `get_operation` rebuilds it from the
    /// account's committed data each time.
    @Test func outcomeIsRebuiltAfterRestartFromASecondConnectionAndWithTheAgentStoreRecreated() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let started = try await FixtureCommandRun.start(client, holdSteps: 0, label: "kept")
            try await kit.settle()
            let first = try await started.read(through: client)

            // Act
            let second = try await kit.connect(as: kit.lastApprovedIdentity)
            let fromSecond = try await started.read(through: second)
            try await second.disconnect()
            await second.stop()
            try await client.disconnect()
            await client.stop()
            try await kit.quitApp()
            try await kit.restartAgentAlone()
            let restarted = try await kit.connect(as: kit.lastApprovedIdentity)
            let afterRestart = try await started.read(through: restarted)
            try await restarted.disconnect()
            await restarted.stop()
            try await kit.restartAgentAlone(recreatingAgentStore: true)
            let recreated = try await kit.connect(as: kit.lastApprovedIdentity)
            let afterRecreation = try await started.read(through: recreated)
            try await recreated.disconnect()
            await recreated.stop()

            // Assert
            #expect(try FixtureCommandRun.outcome(of: first) == "succeeded kept 0")
            #expect(try FixtureCommandRun.outcome(of: fromSecond) == "succeeded kept 0")
            #expect(try FixtureCommandRun.outcome(of: afterRestart) == "succeeded kept 0")
            #expect(try FixtureCommandRun.outcome(of: afterRecreation) == "succeeded kept 0")
        }
    }

    /// `fail_with` ends a run `failed`: with a shared terminal reason, mapped to its code; with `fixture_refused`, the
    /// kind's registered reason and its sentence.
    @Test func failWithEndsWithTheTerminalReasonOrFixtureRefused() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)

            // Act
            let gaveUp = try await FixtureCommandRun.start(client, holdSteps: 0, label: "shared", failWith: "gave_up")
            let refused = try await FixtureCommandRun.start(client, holdSteps: 0, label: "own", failWith: "fixture_refused")
            try await kit.settle()
            let shared = try await gaveUp.read(through: client)
            let own = try await refused.read(through: client)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try FixtureCommandRun.failure(of: shared) == "failed gave_up")
            #expect(try FixtureCommandRun.failure(of: own) == "failed fixture_refused")
            #expect(try own.member("failure").decode(String.self, at: "message") == "The fixture refused this run.")
        }
    }

    /// A run holding the first of five steps is cancelled with `cancel_operation`: the cancel route submits the kind's
    /// cancel value and answers once the owner imported it (the test carries that import while the call runs), the run
    /// reads `cancelled`, and moving the clock past its remaining steps holds none of them.
    @Test func heldRunIsWithdrawnByCancelOperationThroughTheKindsCancelRule() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let started = try await FixtureCommandRun.start(client, holdSteps: 5, label: "withdrawn")
            try await kit.settle()
            let held = try await started.read(through: client)

            // Act
            let answer = try await kit.cancelCarryingImports(started.operation, through: client)
            let cancel = ToolCallAnswer(answer)
            try await kit.settle()
            let cancelled = try await started.read(through: client)
            for _ in 0..<5 {
                try await FixtureCommandRun.holdOneStep(kit)
            }
            let later = try await started.read(through: client)
            let live = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try FixtureCommandRun.progress(of: held) == "running 0/5")
            #expect(cancel == ToolCallAnswer(isError: false, leadingCode: ""))
            #expect(try answer.member("structured").decode(String.self, at: "state") == "cancelled")
            #expect(try cancelled.decode(String.self, at: "state") == "cancelled")
            #expect(try later.decode(String.self, at: "state") == "cancelled")
            #expect(live == [])
        }
    }
}

/// What the generic tests need to call `fixture_command` (agent access 17.4): a run of no held steps, which succeeds as
/// soon as it is imported and changes nothing at the server, so the default oracle holds.
extension FixtureCommandToolTests: ToolCaseProvider {
    /// The case.
    static let toolCase = ToolCase("fixture_command", arguments: ["label": .literal("generic"), "hold_steps": .literal(0)])
}

/// One `fixture_command` call and its operation (agent access 7.2), read back through `get_operation`.
struct FixtureCommandRun: Sendable {
    /// The operation's handle.
    let operation: String
    /// The call's report.
    let report: JSONView

    /// Calls `fixture_command` through `client` with `wait_seconds: 0`, so the call answers at once.
    static func start(
        _ client: MCPClientPeer, holdSteps: Int64, label: String, failWith: String? = nil, requestID: String? = nil
    ) async throws -> FixtureCommandRun {
        var arguments: JSONObject = ["hold_steps": .number(JSONNumber(holdSteps)), "label": .string(label), "wait_seconds": 0]
        if let failWith {
            arguments["fail_with"] = .string(failWith)
        }
        if let requestID {
            arguments["client_request_id"] = .string(requestID)
        }
        let answer = try await client.callTool("fixture_command", arguments: arguments)
        guard let report = try? answer.member("structured"), let operation = try? report.decode(String.self, at: "operation") else {
            throw FixtureCommandRunFailure.notStarted(ToolCallAnswer(answer).leadingCode)
        }
        return FixtureCommandRun(operation: operation, report: report)
    }

    /// The operation's report as `get_operation` reads it for `client`.
    func read(through client: MCPClientPeer) async throws -> JSONView {
        try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
    }

    /// Moves every host's clock by one held step's length and settles.
    static func holdOneStep(_ kit: MCPScenario) async throws {
        try await kit.rig.advance(by: .milliseconds(200))
        try await kit.settle()
    }

    /// `state done/total`, or the state alone without progress.
    static func progress(of report: JSONView) throws -> String {
        let state = try report.decode(String.self, at: "state")
        guard let progress = try? report.member("progress") else {
            return state
        }
        return "\(state) \(try progress.decode(Int64.self, at: "done"))/\(try progress.decode(Int64.self, at: "total"))"
    }

    /// `state label steps`, or the state alone without an outcome.
    static func outcome(of report: JSONView) throws -> String {
        let state = try report.decode(String.self, at: "state")
        guard let outcome = try? report.member("outcome") else {
            return state
        }
        return "\(state) \(try outcome.decode(String.self, at: "label")) \(try outcome.decode(Int64.self, at: "steps"))"
    }

    /// `state code`, or the state alone without a failure.
    static func failure(of report: JSONView) throws -> String {
        let state = try report.decode(String.self, at: "state")
        guard let failure = try? report.member("failure") else {
            return state
        }
        return "\(state) \(try failure.decode(String.self, at: "code"))"
    }
}

/// Why a `fixture_command` run could not start.
enum FixtureCommandRunFailure: Error, Equatable {
    /// The call answered no operation; the error code it led with instead.
    case notStarted(String)
}
