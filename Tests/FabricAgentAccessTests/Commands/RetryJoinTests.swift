import FabricAPI
import FabricAccount
@testable import FabricAgentAccess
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

/// A retry whose plan or gates no longer act because the first call's effect landed joins the first call's operation
/// through the request ID's name (agent access 6.3, AA-D9, AA-G16; `CallPipeline.retried`, `CallPipeline.gatedRetry`,
/// `CommandGateway.existing`): a plan that answers `alreadyDone`, a plan that refuses, and a gate that refuses
/// (`not_in_conversation`) each answer with the first call's handle and the status its commit made, and submit
/// nothing. With no earlier command of the name the plan's or gate's answer stands, and the same name with other
/// arguments is `request_id_conflict`. A request ID whose first call stored a Fabric-side step names that step's
/// operation (4.7: the step id derived from the request ID, the command from the step id), so a retry whose plan now
/// finds the state reached, refuses, or submits with no step joins it; one whose first call submitted with no step
/// joins that command when its plan now asks a step.
@Suite(.scratchDirectory)
struct RetryJoinTests {
    /// Alice's grant under Read and Send, every class consented.
    private static let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .readAndSend)

    /// A server for alice under Read and Send with the converse probe.
    private static func server(_ world: CommandWorld) throws -> AccessServer {
        world.server(
            try AccessCatalog { ConverseProbe.self }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// A server for alice under Read and Send with the converse probe, whose steps the allow check reads alice's grant
    /// for and whose client's step URLs refuse custom schemes, so a step answers with its report.
    private static func steppingServer(_ world: CommandWorld) throws -> AccessServer {
        world.steps.grants.grant(grant)
        let client = try #require(ApprovedClient(key: AccessWorld.client, grants: [grant], name: "Test Client", stepURLs: .refusesCustomSchemes))
        return world.server(try AccessCatalog { ConverseProbe.self }, standings: ["approved": .approved(client)], facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// The first call of `arguments` stores its step; the user allows it, the step runner submits its command, and the
    /// command succeeds as `sent`. Answers the first call's outcome.
    private static func stepAllowedAndDone(_ server: AccessServer, _ world: CommandWorld, _ arguments: String) async throws -> CallOutcome {
        let first = try await Self.call(server, "probe_converse", arguments, line: 1, landed: false)
        let row = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(row, .allowed)
        try await server.settleSteps()
        world.alice.set(row.command, status: .succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent"))))
        return first
    }

    /// The converse probe's arguments with `plan`, `label` and the request ID `request`.
    private static func probe(_ plan: String, label: String = "a", request: String) -> String {
        #"{"account":"@alice:example.org","plan":"\#(plan)","label":"\#(label)","client_request_id":"\#(request)","wait_seconds":0}"#
    }

    /// Runs the call of `arguments` on line `line`, with the first call's effect landed when `landed`.
    private static func call(_ server: AccessServer, _ tool: String, _ arguments: String, line: UInt64, landed: Bool) async throws -> CallOutcome {
        let call = try AccessWorld.call(tool, arguments, line: line)
        return await ProbeLanding.$landed.withValue(landed) {
            await server.callTool(call, for: AccessWorld.peer())
        }
    }

    /// The first call submits; once its command succeeded the same call's plan finds the state reached (`alreadyDone`)
    /// or refuses (`conversation_not_found`), and the retry answers the first call's handle with its `succeeded`
    /// report, not `already_done` without an operation and not the plan's refusal; nothing more is submitted.
    @Test(arguments: ["done_once_landed", "refused_once_landed"])
    func retryWhosePlanNoLongerActsJoinsTheFirstOperation(plan: String) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let arguments = Self.probe(plan, request: "retry-1")
        let first = try await Self.call(server, "probe_converse", arguments, line: 1, landed: false)
        let id = try #require(world.alice.submitted.first?.id)
        world.alice.set(id, status: .succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent"))))

        // Act
        let retry = try await Self.call(server, "probe_converse", arguments, line: 2, landed: true)

        // Assert
        #expect(first.handle != nil)
        #expect(retry.errorCode == nil)
        #expect(retry.handle == first.handle)
        #expect(retry.state == "succeeded")
        #expect(retry.value(at: "already_done") == nil)
        #expect(retry.value(at: "outcome", "label") == "sent")
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// With no earlier command under the request ID, a plan that finds the state reached answers `already_done` with
    /// no handle, and a plan that refuses keeps its refusal; nothing is submitted.
    @Test func planThatNoLongerActsWithoutAnEarlierCommandKeepsItsAnswer() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let done = try await Self.call(server, "probe_converse", Self.probe("done_once_landed", request: "fresh-1"), line: 1, landed: true)
        let refused = try await Self.call(server, "probe_converse", Self.probe("refused_once_landed", request: "fresh-2"), line: 2, landed: true)

        // Assert
        #expect(done.errorCode == nil)
        #expect(done.handle == nil)
        #expect(done.value(at: "already_done") == .bool(true))
        #expect(refused.errorCode == "conversation_not_found")
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// The request ID of a command with other arguments, called again with a plan that no longer acts, is
    /// `request_id_conflict`, never the other command's report nor the plan's own answer.
    @Test(arguments: ["done_once_landed", "refused_once_landed"])
    func otherArgumentsWhosePlanNoLongerActsAreAConflict(plan: String) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        _ = try await Self.call(server, "probe_converse", Self.probe(plan, label: "a", request: "shared"), line: 1, landed: false)

        // Act
        let other = try await Self.call(server, "probe_converse", Self.probe(plan, label: "b", request: "shared"), line: 2, landed: true)

        // Assert
        #expect(other.errorCode == "request_id_conflict")
        #expect(other.handle == nil)
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// The first call's plan asks a Fabric-side step, which the user allows and whose command succeeds; once that
    /// effect landed the same call's plan finds the state reached, refuses, or submits with no step (as `message_person`
    /// sends into the chat its first-contact step made), and the retry answers the step's handle with its `succeeded`
    /// report: no `already_done` without an operation, no refusal, and nothing submitted beyond the step's command (the
    /// breach: the gateway looked the request ID's own name up and never the step's, so `step_then_submit` sent
    /// again).
    @Test(arguments: ["step_then_done", "step_then_refused", "step_then_submit"])
    func retryAfterAStepJoinsTheStepsOperation(plan: String) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.steppingServer(world)
        let arguments = Self.probe(plan, request: "stepped-1")
        let first = try await Self.stepAllowedAndDone(server, world, arguments)
        let row = try #require(await world.steps.store.all.first)

        // Act
        let retry = try await Self.call(server, "probe_converse", arguments, line: 2, landed: true)

        // Assert
        #expect(first.handle == OperationHandle(row.command).text)
        #expect(retry.errorCode == nil)
        #expect(retry.handle == first.handle)
        #expect(retry.state == "succeeded")
        #expect(retry.value(at: "already_done") == nil)
        #expect(retry.value(at: "outcome", "label") == "sent")
        #expect(world.alice.submitted.map(\.id) == [row.command])
        #expect(await world.steps.store.all.count == 1)
        await world.finish()
    }

    /// The request ID of an allowed step, called again with other arguments once its effect landed, is
    /// `request_id_conflict` whatever the plan now answers, and submits nothing more.
    @Test(arguments: ["step_then_done", "step_then_refused", "step_then_submit"])
    func otherArgumentsAfterAStepAreAConflict(plan: String) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.steppingServer(world)
        _ = try await Self.stepAllowedAndDone(server, world, Self.probe(plan, label: "a", request: "stepped-shared"))

        // Act
        let other = try await Self.call(server, "probe_converse", Self.probe(plan, label: "b", request: "stepped-shared"), line: 2, landed: true)

        // Assert
        #expect(other.errorCode == "request_id_conflict")
        #expect(other.handle == nil)
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// The first call submits with no step and its command succeeds; the same call's plan then asks a step (the user
    /// turned an "Ask before" option on), and the retry answers the first call's handle with its report and stores no
    /// step, so no Allow can act a second time.
    @Test func retryWhosePlanNowAsksAStepJoinsTheFirstCommand() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.steppingServer(world)
        let arguments = Self.probe("submit_then_step", request: "unstepped-1")
        let first = try await Self.call(server, "probe_converse", arguments, line: 1, landed: false)
        let id = try #require(world.alice.submitted.first?.id)
        world.alice.set(id, status: .succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent"))))

        // Act
        let retry = try await Self.call(server, "probe_converse", arguments, line: 2, landed: true)

        // Assert
        #expect(first.handle != nil)
        #expect(retry.errorCode == nil)
        #expect(retry.handle == first.handle)
        #expect(retry.state == "succeeded")
        #expect(await world.steps.store.all.isEmpty)
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }

    /// A retry the room gate refuses because the first call's effect landed (alice no longer joined) answers the first
    /// call's handle with its report; the same refusal under a request ID no command holds stays
    /// `not_in_conversation`, and so does a call with no request ID; nothing more is submitted.
    @Test func retryTheGateRefusesJoinsTheFirstOperation() async throws {
        // Arrange
        let world = CommandWorld()
        let catalog = try AccessCatalog { OrderedProbe.self }
        let joined = world.server(catalog, standings: ["approved": AccessWorld.sender], facts: try AccessWorld.joinedFacts())
        let left = world.server(
            catalog, standings: ["approved": AccessWorld.sender],
            facts: FixedFacts(
                accounts: [AccessWorld.aliceKey: AccessWorld.member()],
                rooms: [AccessWorld.room: try AccessWorld.joined(levels: #"{"users":{"@alice:example.org":100}}"#, membership: .notJoined(.left))]))
        let ordered = { (request: String?) in
            let named = request.map { #","client_request_id":"\#($0)""# } ?? ""
            return #"{"conversation":"!design:example.org","label":"a","wait_seconds":0\#(named)}"#
        }
        let first = try await Self.call(joined, "ordered_probe", ordered("gated-1"), line: 1, landed: false)
        let id = try #require(world.alice.submitted.first?.id)
        world.alice.set(id, status: .succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent"))))

        // Act
        let retry = try await Self.call(left, "ordered_probe", ordered("gated-1"), line: 2, landed: false)
        let fresh = try await Self.call(left, "ordered_probe", ordered("gated-2"), line: 3, landed: false)
        let unnamed = try await Self.call(left, "ordered_probe", ordered(nil), line: 4, landed: false)

        // Assert
        #expect(first.handle != nil)
        #expect(retry.errorCode == nil)
        #expect(retry.handle == first.handle)
        #expect(retry.state == "succeeded")
        #expect(fresh.errorCode == "not_in_conversation")
        #expect(unnamed.errorCode == "not_in_conversation")
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }
}
