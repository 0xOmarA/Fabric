import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// `get_operation` and `cancel_operation` over in-process doubles (agent access 15.15, 15.16, 7.3, 4.2 rule 5): an
/// operation is answered only for the client its command's origin names, its outcome rebuilt by the tool that started
/// it, with or without the index row; the cancel route withdraws a queued command, submits an imported send's cancel
/// value, answers `not_cancellable` for a kind with no cancel rule and a finished operation's final report unchanged,
/// with no class check and no step.
@Suite(.scratchDirectory)
struct OperationToolTests {
    /// Bob's client, approved on alice's first account too.
    private static let otherClient = ClientKey(sha256Digest: Array(repeating: 9, count: 32))

    /// A server with the probe tools and both framework tools, for alice's client and another client on her account.
    private static func server(_ world: CommandWorld) throws -> AccessServer {
        let other = AccessGrant(
            client: otherClient, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .readAndSend,
            consentedClasses: Set(ActionClass.allCases), generation: 1)
        return world.server(
            try AccessCatalog.production().adding(try AccessCatalog { ConverseProbe.self }),
            standings: [
                "approved": AccessWorld.sender,
                "other": ApprovedClient(key: otherClient, grants: [other], name: "Test Client").map(ClientStanding.approved) ?? .notApproved(otherClient),
            ], facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// The handle of a probe the approved client submitted.
    private static func submitProbe(_ server: AccessServer) async throws -> String {
        let outcome = await server.callTool(
            try AccessWorld.call("probe_converse", #"{"plan":"acts_converse","label":"a","wait_seconds":0}"#), for: AccessWorld.peer())
        return try #require(outcome.handle)
    }

    /// The arguments naming `handle`.
    private static func naming(_ handle: String) -> String {
        #"{"operation":"\#(handle)"}"#
    }

    /// A succeeded operation's report carries the outcome the tool that started it rebuilds from the kind's success
    /// value; with the index row gone (a recreated `agent.sqlite`) the operation is still found on the client's
    /// account and answers the same.
    @Test func getOperationRebuildsTheOutcomeWithOrWithoutTheIndexRow() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let handle = try await Self.submitProbe(server)
        let id = try #require(world.alice.submitted.first?.id)
        world.alice.set(id, status: .succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent"))))

        // Act
        let indexed = await server.callTool(try AccessWorld.call("get_operation", Self.naming(handle)), for: AccessWorld.peer())
        await world.index.clear()
        let unindexed = await server.callTool(try AccessWorld.call("get_operation", Self.naming(handle)), for: AccessWorld.peer())

        // Assert
        #expect(indexed.state == "succeeded")
        #expect(indexed.value(at: "tool") == "probe_converse")
        #expect(indexed.value(at: "outcome") == ["kind": "test_probe", "label": "sent"])
        #expect(unindexed.structured == indexed.structured)
    }

    /// Another client's handle, an unknown one and a malformed one are each `operation_not_found`, for reading and
    /// for cancelling, and nothing is submitted for them.
    @Test func anotherClientsUnknownOrMalformedHandleIsNotFound() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let handle = try await Self.submitProbe(server)
        let unknown = OperationHandle(CommandID.random()).text

        // Act
        let codes = [
            await server.callTool(try AccessWorld.call("get_operation", Self.naming(handle)), for: AccessWorld.peer("other", connection: 2)).errorCode,
            await server.callTool(try AccessWorld.call("cancel_operation", Self.naming(handle)), for: AccessWorld.peer("other", connection: 2)).errorCode,
            await server.callTool(try AccessWorld.call("get_operation", Self.naming(unknown)), for: AccessWorld.peer()).errorCode,
            await server.callTool(try AccessWorld.call("get_operation", Self.naming("op_short")), for: AccessWorld.peer()).errorCode,
        ]

        // Assert
        #expect(codes == ["operation_not_found", "operation_not_found", "operation_not_found", "invalid_argument"])
        #expect(world.alice.submitted.count == 1)
    }

    /// An account whose store cannot be read answers `account_unavailable` for reading and for cancelling an
    /// operation on it, never `operation_not_found`, which would tell the model to submit it again; nothing is
    /// submitted for the cancellation.
    @Test func unreadableAccountIsUnavailableNeverNotFound() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let handle = try await Self.submitProbe(server)
        world.alice.failLookups(with: .io(code: 10))

        // Act
        let codes = [
            await server.callTool(try AccessWorld.call("get_operation", Self.naming(handle)), for: AccessWorld.peer()).errorCode,
            await server.callTool(try AccessWorld.call("cancel_operation", Self.naming(handle)), for: AccessWorld.peer()).errorCode,
        ]

        // Assert
        #expect(codes == ["account_unavailable", "account_unavailable"])
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// With the index row gone, an unreadable account earlier in grant order does not hide an operation another
    /// account holds: the search moves past it and finds the operation there.
    @Test func unreadableAccountDoesNotHideAnOperationOnAnother() async throws {
        // Arrange
        let world = CommandWorld()
        let both = AccessWorld.approved([
            AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .readAndSend),
            AccessWorld.grant(AccessWorld.aliceWork, key: AccessWorld.aliceWorkKey, scope: .readAndSend),
        ])
        let server = world.server(
            try AccessCatalog.production().adding(try AccessCatalog { ConverseProbe.self }), standings: ["approved": both],
            facts: FixedFacts(accounts: [:], rooms: [:]))
        let submitted = await server.callTool(
            try AccessWorld.call("probe_converse", #"{"account":"@alice:work.example.org","plan":"acts_converse","label":"a","wait_seconds":0}"#),
            for: AccessWorld.peer())
        let handle = try #require(submitted.handle)
        await world.index.clear()
        world.alice.failLookups(with: .io(code: 10))

        // Act
        let found = await server.callTool(try AccessWorld.call("get_operation", Self.naming(handle)), for: AccessWorld.peer())

        // Assert
        #expect(found.errorCode == nil)
        #expect(found.handle == handle)
        #expect(found.state == "queued")
        await world.finish()
    }

    /// An operation waiting for the user answers a complete waiting report with its handle and
    /// `needs_you_in_fabric: true`; a failed one carries the mapped failure with the server's error code.
    @Test func needsUserAndFailedOperationsAnswerCompleteReports() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let waiting = try await Self.submitProbe(server)
        let waitingID = try #require(world.alice.submitted.last?.id)
        let reason = NeedsUserReason(
            wait: .forYouInFabric, sentence: "Fabric needs your password to finish this.", destination: .parkedIntent(waitingID),
            answer: .parkSheet(.interactiveAuthRequired))
        world.alice.set(waitingID, status: .needsUser(reason))
        let failing = await server.callTool(
            try AccessWorld.call("probe_converse", #"{"plan":"acts_converse","label":"b","wait_seconds":0}"#, line: 2), for: AccessWorld.peer())
        let failingID = try #require(world.alice.submitted.last?.id)
        world.alice.set(failingID, status: .failed(.terminal(.rejected(try ErrorCode("M_FORBIDDEN")))))

        // Act
        let needsUser = await server.callTool(try AccessWorld.call("get_operation", Self.naming(waiting)), for: AccessWorld.peer())
        let failed = await server.callTool(try AccessWorld.call("get_operation", Self.naming(try #require(failing.handle))), for: AccessWorld.peer())

        // Assert
        #expect(needsUser.state == "waiting")
        #expect(needsUser.handle == waiting)
        #expect(needsUser.value(at: "waiting") == "for_you_in_fabric")
        #expect(needsUser.value(at: "needs_you_in_fabric") == true)
        #expect(failed.state == "failed")
        #expect(failed.value(at: "failure", "code") == "server_refused")
        #expect(failed.value(at: "failure", "errcode") == "M_FORBIDDEN")
    }

    /// The cancel route withdraws a command still in the inbox with `work.withdrawCommand` naming it, whatever its
    /// class: a queued operation of a step class (as an allowed step leaves it) is withdrawn with no class check.
    @Test func cancelWithdrawsAQueuedCommandWithNoClassCheck() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let id = CommandID.random()
        let origin = AgentAccessOrigin(
            client: AccessWorld.client, tool: try CommandTag("probe_converse"), arguments: try ArgumentDigest(bytes: Array(repeating: 1, count: 32)))
        world.alice.insert(
            OperationRecord(command: id, kind: ProbeCommand.kind, origin: .agentAccess(origin), payload: ProbeCommand(.acts(.moderation)).jsonValue(), status: .queued))
        world.alice.whenWithdrawn(id, reads: .cancelled)

        // Act
        let outcome = await server.callTool(try AccessWorld.call("cancel_operation", Self.naming(OperationHandle(id).text)), for: AccessWorld.peer())

        // Assert
        #expect(outcome.handle == OperationHandle(id).text)
        #expect(outcome.state == "cancelled")
        let withdrawal = try #require(world.alice.submitted.first)
        #expect(world.alice.submitted.count == 1)
        #expect(withdrawal.kind == WithdrawCommand.kind)
        #expect(withdrawal.payload == WithdrawCommand(target: id).jsonValue())
    }

    /// A send the owner imported just before the withdrawal reached the inbox is not left to go out: the withdrawal
    /// removes nothing, so the route cancels it as an imported send with `sync.cancelOutgoing`, and the answer is that
    /// cancel's, never the send's report as if the withdrawal had worked.
    @Test func cancelOfASendImportedBeforeItsWithdrawalCancelsTheImportedSend() async throws {
        // Arrange
        let world = CommandWorld()
        let origin = AgentAccessOrigin(
            client: AccessWorld.client, tool: try CommandTag("probe_converse"), arguments: try ArgumentDigest(bytes: Array(repeating: 1, count: 32)))
        let send = SendRoomEventCommand(
            room: AccessWorld.room, transaction: try TransactionId("fixed"), eventType: try EventType("m.room.message"), content: ["body": "hi"])
        let sendID = CommandID.random()
        world.alice.insert(
            OperationRecord(command: sendID, kind: SendRoomEventCommand.kind, origin: .agentAccess(origin), payload: send.jsonValue(), status: .queued))
        world.alice.whenWithdrawn(sendID, reads: .waiting(.forNetwork))
        world.alice.importSubmissions(of: CancelOutgoingCommand.kind, as: .failed(.registered(CancelOutgoingCommand.tooLate)))
        let server = try Self.server(world)

        // Act
        let cancel = await server.callTool(try AccessWorld.call("cancel_operation", Self.naming(OperationHandle(sendID).text)), for: AccessWorld.peer())

        // Assert
        #expect(world.alice.submitted.map(\.kind) == [WithdrawCommand.kind, CancelOutgoingCommand.kind])
        #expect(world.alice.submitted.last?.payload == CancelOutgoingCommand(room: AccessWorld.room, item: try TransactionId("fixed")).jsonValue())
        #expect(cancel.errorCode == "too_late_to_cancel")
    }

    /// An imported send is cancelled with `sync.cancelOutgoing` built from the send's own payload, which the owner
    /// imports; an imported kind with no cancel rule is `not_cancellable`; a finished operation returns its final report
    /// and nothing is submitted for it.
    @Test func cancelOfAnImportedCommandFollowsItsKindsCancelRule() async throws {
        // Arrange
        let world = CommandWorld()
        world.alice.importSubmissions(
            of: CancelOutgoingCommand.kind,
            as: .succeeded(RegisteredSuccess(kind: CancelOutgoingCommand.kind, success: RoomSuccess(room: AccessWorld.room))))
        let server = try Self.server(world)
        let origin = AgentAccessOrigin(
            client: AccessWorld.client, tool: try CommandTag("probe_converse"), arguments: try ArgumentDigest(bytes: Array(repeating: 1, count: 32)))
        let send = SendRoomEventCommand(
            room: AccessWorld.room, transaction: try TransactionId("fixed"), eventType: try EventType("m.room.message"), content: ["body": "hi"])
        let sendID = CommandID.random()
        let probeID = CommandID.random()
        let doneID = CommandID.random()
        world.alice.insert(
            OperationRecord(command: sendID, kind: SendRoomEventCommand.kind, origin: .agentAccess(origin), payload: send.jsonValue(), status: .waiting(.forNetwork)))
        world.alice.insert(
            OperationRecord(command: probeID, kind: ProbeCommand.kind, origin: .agentAccess(origin), payload: ProbeCommand(.acts(.converse)).jsonValue(), status: .running(.unmeasured)))
        world.alice.insert(OperationRecord(command: doneID, kind: ProbeCommand.kind, origin: .agentAccess(origin), payload: nil, status: .cancelled))

        // Act
        let sendCancel = await server.callTool(try AccessWorld.call("cancel_operation", Self.naming(OperationHandle(sendID).text)), for: AccessWorld.peer())
        let probeCancel = await server.callTool(try AccessWorld.call("cancel_operation", Self.naming(OperationHandle(probeID).text)), for: AccessWorld.peer())
        let doneCancel = await server.callTool(try AccessWorld.call("cancel_operation", Self.naming(OperationHandle(doneID).text)), for: AccessWorld.peer())

        // Assert
        #expect(sendCancel.state == "waiting")
        #expect(world.alice.submitted.map(\.kind) == [CancelOutgoingCommand.kind])
        #expect(world.alice.submitted.first?.payload == CancelOutgoingCommand(room: AccessWorld.room, item: try TransactionId("fixed")).jsonValue())
        #expect(probeCancel.errorCode == "not_cancellable")
        #expect(doneCancel.state == "cancelled")
    }

    /// A cancel whose import the owner declined (the send may already have been delivered) is `too_late_to_cancel` with
    /// its sentence, never the send's report as if the cancel had worked; the send is left as it was.
    @Test func cancelTheOwnerDeclinedIsTooLateToCancel() async throws {
        // Arrange
        let world = CommandWorld()
        world.alice.importSubmissions(of: CancelOutgoingCommand.kind, as: .failed(.registered(CancelOutgoingCommand.tooLate)))
        let server = try Self.server(world)
        let origin = AgentAccessOrigin(
            client: AccessWorld.client, tool: try CommandTag("probe_converse"), arguments: try ArgumentDigest(bytes: Array(repeating: 1, count: 32)))
        let send = SendRoomEventCommand(
            room: AccessWorld.room, transaction: try TransactionId("fixed"), eventType: try EventType("m.room.message"), content: ["body": "hi"])
        let sendID = CommandID.random()
        world.alice.insert(
            OperationRecord(command: sendID, kind: SendRoomEventCommand.kind, origin: .agentAccess(origin), payload: send.jsonValue(), status: .running(.unmeasured)))

        // Act
        let cancel = await server.callTool(try AccessWorld.call("cancel_operation", Self.naming(OperationHandle(sendID).text)), for: AccessWorld.peer())
        let report = await server.callTool(try AccessWorld.call("get_operation", Self.naming(OperationHandle(sendID).text)), for: AccessWorld.peer())

        // Assert
        #expect(cancel.errorCode == "too_late_to_cancel")
        #expect(world.alice.submitted.map(\.kind) == [CancelOutgoingCommand.kind])
        #expect(report.state == "running")
    }

    /// A cancel whose import met a request of the send on the wire (`cancel_in_flight`, may retry) is submitted again,
    /// and the second import's answer decides: here it cancelled, so the answer is the send's report, no error. One that
    /// meets a request on the wire every time, three times, is `too_late_to_cancel`.
    @Test func cancelThatMetARequestOnTheWireIsAskedAgain() async throws {
        // Arrange
        let succeeded = KindStatus.succeeded(RegisteredSuccess(kind: CancelOutgoingCommand.kind, success: RoomSuccess(room: AccessWorld.room)))
        let inFlight = KindStatus.failed(.registered(CancelOutgoingCommand.inFlight))
        let world = CommandWorld()
        world.alice.importSubmissions(of: CancelOutgoingCommand.kind, as: [inFlight, succeeded])
        let busyWorld = CommandWorld()
        busyWorld.alice.importSubmissions(of: CancelOutgoingCommand.kind, as: [inFlight])
        let origin = AgentAccessOrigin(
            client: AccessWorld.client, tool: try CommandTag("probe_converse"), arguments: try ArgumentDigest(bytes: Array(repeating: 1, count: 32)))
        let send = SendRoomEventCommand(
            room: AccessWorld.room, transaction: try TransactionId("fixed"), eventType: try EventType("m.room.message"), content: ["body": "hi"])
        let sendID = CommandID.random()
        for target in [world, busyWorld] {
            target.alice.insert(
                OperationRecord(command: sendID, kind: SendRoomEventCommand.kind, origin: .agentAccess(origin), payload: send.jsonValue(), status: .running(.unmeasured)))
        }

        let server = try Self.server(world)
        let busyServer = try Self.server(busyWorld)

        // Act
        let askedAgain = await server.callTool(try AccessWorld.call("cancel_operation", Self.naming(OperationHandle(sendID).text)), for: AccessWorld.peer())
        let alwaysBusy = await busyServer.callTool(try AccessWorld.call("cancel_operation", Self.naming(OperationHandle(sendID).text)), for: AccessWorld.peer())

        // Assert
        #expect(askedAgain.errorCode == nil)
        #expect(world.alice.submitted.map(\.kind) == [CancelOutgoingCommand.kind, CancelOutgoingCommand.kind])
        #expect(alwaysBusy.errorCode == "too_late_to_cancel")
        #expect(busyWorld.alice.submitted.count == 3)
    }

    /// `get_operation`'s outcome is listed as the union of the catalog's command tools' outcomes, generated when the
    /// catalog is built, so a new command tool extends it with no edit: the production tools' outcomes, then the
    /// probes'.
    @Test func getOperationListsTheUnionOfTheCommandToolsOutcomes() async throws {
        // Arrange
        let production = try AccessCatalog.production()
        let catalog = try production.adding(
            try AccessCatalog {
                ConverseProbe.self
                OrderedProbe.self
            })

        // Act
        let base = Self.outcomeUnion(of: try #require(production.tool(named: "get_operation")?.descriptor.outputSchema))
        let get = try #require(catalog.tool(named: "get_operation")?.descriptor.outputSchema)

        // Assert
        guard let union = Self.outcomeUnion(of: get) else {
            Issue.record("get_operation's outcome has no union")
            return
        }
        #expect(union == (base ?? []) + [ProbeOutcome.schema.value, ProbeOutcome.schema.value])
    }

    /// The `anyOf` of the `outcome` property of an output schema, or `nil` when it has none.
    private static func outcomeUnion(of schema: JSONValue) -> [JSONValue]? {
        guard case .object(let root) = schema, case .object(let properties)? = root["properties"], case .object(let outcome)? = properties["outcome"],
            case .array(let union)? = outcome["anyOf"]
        else {
            return nil
        }
        return union
    }
}
