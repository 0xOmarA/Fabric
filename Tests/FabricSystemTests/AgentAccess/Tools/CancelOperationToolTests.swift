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
    /// imports it, submits its withdrawal (`work.withdrawCommand`), waits for the owner's import as long as the gateway
    /// does and answers the report as committed data shows it, still `queued`; once the app runs again it imports the
    /// withdrawal first, the report reads `cancelled` and the server never sees the message.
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
            let cancelAnswer = try await Self.cancel(run.operation, in: kit, through: client, outwaiting: Self.longerThanTheImportWait)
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

/// `cancel_operation` of a `send_message` the app is sending to tuwunel, against the three ways a send can stand when the
/// cancel arrives: still in the queue, its only attempt refused before a byte of it was written, and its request written
/// and its answer cut. A cancel never answers as if it worked when it did not: the first two are cancelled and never
/// reach the server, the third is `too_late_to_cancel` and reaches the server once.
extension CancelOperationToolTests {
    /// The `PUT` of a message into a room.
    static let sendPath = ProxyMatch(method: .put, path: "^/_matrix/client/v3/rooms/[^/]+/send/m\\.room\\.message/[^/]+$")

    /// A second message queued behind one the proxy holds is cancelled: the report reads `cancelled`, and once the held
    /// message reaches bob the cancelled one never does.
    @Test func cancelOfASendStillQueuedCancelsItAndItNeverArrives() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom
            let app = try #require(kit.runningApp)
            _ = try await app.listener.addRule(Self.sendPath, .delay(.seconds(1), at: .request), times: 1)
            let held = try await Self.send("Held at the proxy", to: room, through: client)
            let queued = try await Self.send("Queued behind it", to: room, through: client)
            try await kit.settle()

            // Act
            let cancel = try await Self.cancel(queued, in: kit, through: client).member("structured")
            try await kit.rig.advance(by: .seconds(1))
            try await kit.settle()
            try await kit.rig.advance(by: MCPScenario.commitSignalWindows)
            try await kit.settle()
            let first = try await client.callTool("get_operation", arguments: ["operation": .string(held)]).member("structured")
            let bodies = try await kit.rig.messages(in: room, as: kit.world.bob).compactMap(\.body)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try cancel.decode(String.self, at: "state") == "cancelled")
            #expect(try first.decode(String.self, at: "state") == "succeeded")
            #expect(bodies.contains("Held at the proxy"))
            #expect(!bodies.contains("Queued behind it"))
        }
    }

    /// A message whose only attempt met a refused connection (the proxy stopped listening, so no byte of its `PUT` was
    /// written) is cancelled although its bytes are frozen; once the proxy listens again a later message reaches bob and
    /// the cancelled one never does.
    @Test func cancelOfASendWhoseOnlyAttemptWasRefusedCancelsItAndItNeverArrives() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom
            let app = try #require(kit.runningApp)
            try await kit.settle()
            try await app.listener.refuse()
            let refused = try await Self.send("Refused at the door", to: room, through: client)
            try await kit.settle()
            let before = try await client.callTool("get_operation", arguments: ["operation": .string(refused)]).member("structured")
            let intents = try await kit.owningHost.command("probe", ["probe": "intents", "account": .string(kit.world.alice.key.rawValue)])
            let intentsBeforeTheCancel = String(decoding: try intents.member("intents").value().encoded(), as: UTF8.self)

            // Act
            let cancelAnswer = try await Self.cancel(refused, in: kit, through: client)
            let cancelState = try? cancelAnswer.member("structured").decode(String.self, at: "state")
            try await app.listener.accept()
            let laterReport = try await kit.callWaitingForItsEnd(
                "send_message", ["conversation": .string(room.rawValue), "markdown": "Sent after the door opened"], through: client)
            let after = try await client.callTool("get_operation", arguments: ["operation": .string(refused)]).member("structured")
            let bodies = try await kit.rig.messages(in: room, as: kit.world.bob).compactMap(\.body)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try before.decode(String.self, at: "state") != "succeeded")
            #expect(
                cancelState == "cancelled",
                "the cancel answered \((try? Self.text(of: cancelAnswer)) ?? "nothing"); the owner's intents before it: \(intentsBeforeTheCancel)")
            #expect(try after.decode(String.self, at: "state") == "cancelled")
            #expect(try laterReport.decode(String.self, at: "state") == "succeeded")
            #expect(bodies.contains("Sent after the door opened"))
            #expect(!bodies.contains("Refused at the door"))
        }
    }

    /// A message whose `PUT` the proxy forwarded and whose answer it cut may have been delivered: the cancel answers
    /// `too_late_to_cancel` in words and changes nothing, `get_operation` still reports it going on, and once the app
    /// sends it again (the same transaction) bob reads it exactly once and the operation succeeds. The proxy drops the
    /// first two forwards: URLSession sends an idempotent request again by itself once its connection drops unanswered.
    @Test func cancelOfASendWrittenThenCutIsTooLateAndItArrivesOnce() async throws {
        try await MCPScenario.with { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom
            let app = try #require(kit.runningApp)
            _ = try await app.listener.addRule(Self.sendPath, .dropAfterForward, times: 2)
            let cut = try await Self.send("Written then cut", to: room, through: client)
            try await kit.settle()
            let before = try await client.callTool("get_operation", arguments: ["operation": .string(cut)]).member("structured")

            // Act
            let cancel = try await Self.cancel(cut, in: kit, through: client)
            let during = try await client.callTool("get_operation", arguments: ["operation": .string(cut)]).member("structured")
            try await kit.rig.advance(by: .seconds(60))
            try await kit.settle()
            try await kit.rig.advance(by: MCPScenario.commitSignalWindows)
            try await kit.settle()
            let after = try await client.callTool("get_operation", arguments: ["operation": .string(cut)]).member("structured")
            let bodies = try await kit.rig.messages(in: room, as: kit.world.bob).compactMap(\.body)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try ["running", "waiting"].contains(before.decode(String.self, at: "state")))
            #expect(
                ToolCallAnswer(cancel) == ToolCallAnswer(isError: true, leadingCode: "too_late_to_cancel"),
                "the cancel answered \((try? cancel.member("structured").decode(String.self, at: "state")) ?? "no state")")
            #expect(try Self.text(of: cancel).contains("may already have been delivered"))
            #expect(try ["running", "waiting"].contains(during.decode(String.self, at: "state")))
            #expect(try after.decode(String.self, at: "state") == "succeeded")
            #expect(bodies.filter { $0 == "Written then cut" }.count == 1)
        }
    }

    /// Calls `cancel_operation` of `operation` and returns its answer. The call runs beside the test, which carries
    /// each cancel the agent submits to the owner: it waits for the agent's `commandsSubmitted` signal, settles the rig
    /// (the owner imports the cancel) and moves the clocks by the commit-signal windows, so the agent reads the owner's
    /// commit; a cancel that met a request on the wire is submitted again, and carried again, until the call answers.
    /// A cancel of a send that never left makes no news at the server, so nothing here waits for the owner's long poll.
    /// `outwaiting` moves the clocks further after each submission, past a wait for an import that cannot come (the owner
    /// stopped).
    private static func cancel(
        _ operation: String, in kit: MCPScenario, through client: MCPClientPeer, outwaiting: Duration = .zero
    ) async throws -> JSONView {
        try await kit.rig.settle()
        let before = kit.agent.events(named: "signal").filter { isSubmission($0.data) }.count
        let (progress, report) = AsyncStream.makeStream(of: CancelProgress.self)
        let call = Task {
            do {
                report.yield(.answered(.success(try await client.callTool("cancel_operation", arguments: ["operation": .string(operation)]))))
            } catch {
                report.yield(.answered(.failure(error)))
            }
        }
        let watcher = Task {
            var seen = before
            while !Task.isCancelled {
                var submissions = 0
                let wanted = seen
                _ = try await kit.agent.next(event: "signal") { data in
                    guard isSubmission(data) else {
                        return false
                    }
                    submissions += 1
                    return submissions > wanted
                }
                seen += 1
                report.yield(.submitted)
            }
        }
        defer {
            watcher.cancel()
            call.cancel()
        }
        for await next in progress {
            switch next {
            case .answered(let answer):
                return try answer.get()
            case .submitted:
                try await kit.rig.settle()
                try await kit.rig.advance(by: MCPScenario.commitSignalWindows + outwaiting)
            }
        }
        throw CancelOperationTestFailure.noAnswer
    }

    /// Longer than the gateway waits for the owner to import a cancel (`CommandGateway.cancelImportWait`, 10 s).
    private static let longerThanTheImportWait: Duration = .seconds(30)

    /// What happened while a cancel call ran.
    private enum CancelProgress: Sendable {
        /// The call answered, or failed.
        case answered(Result<JSONView, any Error>)
        /// The agent submitted another cancel.
        case submitted
    }

    /// A cancel call that ended without an answer.
    private enum CancelOperationTestFailure: Error {
        /// The progress stream ended first.
        case noAnswer
    }

    /// Whether a host's `signal` event is a `commandsSubmitted`.
    private static func isSubmission(_ data: JSONView) -> Bool {
        (try? data.decode(String.self, at: "signal")) == "commandsSubmitted"
    }

    /// Starts `send_message` of `markdown` into `room` without waiting and returns its operation handle.
    private static func send(_ markdown: String, to room: RoomId, through client: MCPClientPeer) async throws -> String {
        try await client.callTool("send_message", arguments: ["conversation": .string(room.rawValue), "markdown": .string(markdown), "wait_seconds": 0])
            .member("structured").decode(String.self, at: "operation")
    }

    /// The text of an answer's first content block.
    private static func text(of answer: JSONView) throws -> String {
        try answer.member("content").elements().first?.decode(String.self, at: "text") ?? ""
    }
}

/// What the generic tests need to call `cancel_operation` (agent access 17.4): every argument is synthesised, and the
/// default oracle (no state-changing request) holds for a withdrawal of nothing.
extension CancelOperationToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("cancel_operation")
}
