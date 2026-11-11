import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `cancel_operation` (agent access 15.16) through the production composition and the shipped relay: for an approved
/// client, a well-formed handle nothing names is `operation_not_found`, as another client's would be, while text that
/// is no handle is refused by the input schema as `invalid_argument`, so a guessed or mistyped handle withdraws nothing
/// and reveals nothing. A pending Fabric-side step is withdrawn, so a later Allow sends nothing; a sent message's
/// operation returns its final report unchanged. Until W12.8's `send_message` and `message_person`, the operation is
/// a `fixture_step`'s.
@Suite(.scratchDirectory, .serialized)
struct CancelOperationToolTests {
    /// A well-formed handle nothing names answers `operation_not_found`, and text that is no handle `invalid_argument`.
    @Test func unknownHandleIsNotFoundAndMalformedTextIsRefusedForAnApprovedClient() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)

            // Act
            let unknown = ToolCallAnswer(try await client.callTool("cancel_operation", arguments: ["operation": "op_BBBBBBBBBBBBBBBBBBBBBB"]))
            let malformed = ToolCallAnswer(try await client.callTool("cancel_operation", arguments: ["operation": "not-a-handle"]))
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(unknown == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
            #expect(malformed == ToolCallAnswer(isError: true, leadingCode: "invalid_argument"))
        }
    }
}

extension CancelOperationToolTests {
    /// `cancel_operation` of an operation waiting for its Fabric-side step answers `cancelled` and withdraws the step:
    /// the app's Allow afterwards submits nothing, the operation stays cancelled and the server never sees the message.
    @Test func cancelWithdrawsAPendingStep() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let run = try await FixtureStepRun.start(kit, through: client)

            // Act
            let cancelled = try await client.callTool("cancel_operation", arguments: ["operation": .string(run.operation)]).member("structured")
            try await kit.answerStep(run.step, allow: true)
            let after = try await run.read(through: client).member("structured")
            let sent = try await FixtureStepRun.messages(kit)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try cancelled.decode(String.self, at: "state") == "cancelled")
            #expect(try after.decode(String.self, at: "state") == "cancelled")
            #expect(sent.isEmpty)
        }
    }

    /// `cancel_operation` of an allowed send still in the inbox, while the app that owns the account is stopped before it
    /// imports it, submits its withdrawal (`work.withdrawCommand`) and answers the report as committed data shows it,
    /// still `queued`; once the app runs again it imports the withdrawal first, the report reads `cancelled` and the
    /// server never sees the message.
    @Test func cancelWithdrawsAQueuedSendBeforeItLeaves() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let run = try await FixtureStepRun.start(kit, through: client)
            let app = try await kit.recordStepAnswer(run.step, allow: true)
            try await kit.rig.stop(app)
            try await kit.settle()
            let queued = try await run.read(through: client).member("structured")

            // Act
            let cancelAnswer = try await client.callTool("cancel_operation", arguments: ["operation": .string(run.operation)])
            try await kit.rig.resume(app)
            try await kit.settle()
            let after = try await run.read(through: client).member("structured")
            let sent = try await FixtureStepRun.messages(kit)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try queued.decode(String.self, at: "state") == "queued")
            #expect(try cancelAnswer.member("structured").decode(String.self, at: "state") == "queued")
            #expect(try after.decode(String.self, at: "state") == "cancelled")
            #expect(sent.isEmpty)
        }
    }

    /// `cancel_operation` of a message already sent returns the operation's final report unchanged: `succeeded`, with
    /// the event the server holds, and the message stays.
    @Test func cancelOfASentMessageReturnsItsFinalReport() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let run = try await FixtureStepRun.start(kit, through: client)
            try await kit.answerStep(run.step, allow: true)

            // Act
            let answer = try await client.callTool("cancel_operation", arguments: ["operation": .string(run.operation)]).member("structured")
            try await kit.settle()
            let sent = try await FixtureStepRun.messages(kit)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try answer.decode(String.self, at: "state") == "succeeded")
            #expect(try [answer.member("outcome").decode(String.self, at: "event_id")] == sent)
        }
    }
}

extension CancelOperationToolTests {
    /// Another client's handle is `operation_not_found` both while the operation waits for its Fabric-side step and once
    /// its message was sent, and withdraws nothing: the owner's Allow afterwards sends the message once, and the owner's
    /// report reads `succeeded`.
    @Test func cancelOfAnotherClientsHandleIsNotFound() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let owner = try await kit.client(.readAndSend)
            let other = try await kit.client(.readAndSend)
            let run = try await FixtureStepRun.start(kit, through: owner)

            // Act
            let whileWaiting = ToolCallAnswer(try await other.callTool("cancel_operation", arguments: ["operation": .string(run.operation)]))
            try await kit.answerStep(run.step, allow: true)
            let afterSending = ToolCallAnswer(try await other.callTool("cancel_operation", arguments: ["operation": .string(run.operation)]))
            let report = try await run.read(through: owner).member("structured")
            let sent = try await FixtureStepRun.messages(kit)
            for client in [owner, other] {
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            #expect(whileWaiting == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
            #expect(afterSending == ToolCallAnswer(isError: true, leadingCode: "operation_not_found"))
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(sent.count == 1)
        }
    }

    /// An imported operation of a kind with no cancel rule after import (`sync.membership`'s `beforeImportOnly`, here a
    /// `fixture_moderate` kick the app is sending while the server has not yet seen the request) is `not_cancellable`
    /// and stays as it was: still `running`, and once the request reaches the server the kick holds and the operation
    /// reads `succeeded`.
    @Test func cancelOfAnImportedOperationWithoutACancelRuleIsNotCancellable() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let bob = kit.world.bob.userID
            let app = try #require(kit.runningApp)
            _ = try await app.listener.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/rooms/[^/]+/kick$"), .delay(.seconds(1), at: .request), times: 1)
            let arguments: JSONObject = ["conversation": .string(room.rawValue), "person": .string(bob.rawValue), "action": "kick", "wait_seconds": 0]
            let operation = try await client.callTool("fixture_moderate", arguments: arguments).member("structured").decode(String.self, at: "operation")
            try await kit.settle()
            let step = try #require(try kit.postedSteps().first)
            try await kit.answerStep(step, allow: true)
            let before = try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")

            // Act
            let cancel = ToolCallAnswer(try await client.callTool("cancel_operation", arguments: ["operation": .string(operation)]))
            let unchanged = try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
            try await kit.rig.advance(by: .seconds(1))
            try await kit.settle()
            let after = try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
            let membership = try await kit.membership(of: bob, in: room)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try before.decode(String.self, at: "state") == "running")
            #expect(cancel == ToolCallAnswer(isError: true, leadingCode: "not_cancellable"))
            #expect(try unchanged.decode(String.self, at: "state") == "running")
            #expect(try after.decode(String.self, at: "state") == "succeeded")
            #expect(membership == "leave")
        }
    }
}

/// What the generic tests need to call `cancel_operation` (agent access 17.4): every argument is synthesised, and the
/// default oracle (no state-changing request) holds for a withdrawal of nothing.
extension CancelOperationToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("cancel_operation")
}
