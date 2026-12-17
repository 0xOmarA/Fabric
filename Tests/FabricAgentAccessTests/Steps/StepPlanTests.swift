import FabricAccount
@testable import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

@Suite(.scratchDirectory)
struct StepPlanTests {
    /// Alice's grant under Read and Send, every class consented.
    private static let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .readAndSend)

    private static func server(_ world: CommandWorld) throws -> AccessServer {
        world.steps.grants.grant(grant)
        let client = try #require(ApprovedClient(key: AccessWorld.client, grants: [grant], name: "Test Client"))
        return world.server(
            try AccessCatalog.production().adding(
                try AccessCatalog {
                    StepProbe.self
                }), standings: ["approved": .approved(client)],
            facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// The arguments of a step probe over `payload`.
    private static func arguments(_ payload: String, label: String = "a") -> String {
        #"{"payload":"\#(payload)","label":"\#(label)","wait_seconds":0}"#
    }

    /// The body of `row`, opened under alice's keys.
    private static func body(of row: AccessStepRow) async throws -> StepBody {
        try #require(StepSealer.open(row, keys: try await FixedKeys().keys(for: row.account)))
    }

    /// A step plan answers the operation waiting for the user in Fabric, saying truthfully that it waits for approval and
    /// when it lapses with nothing done, stores one pending step and an index row, and submits nothing.
    @Test func stepPlanStoresItsStepAndSubmitsNothing() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)

        let outcome = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let rows = await world.steps.store.all

        #expect(outcome.state == "waiting")
        #expect(outcome.value(at: "waiting") == "for_you_in_fabric")
        #expect(outcome.value(at: "needs_you_in_fabric") == true)
        #expect(outcome.value(at: "approval", "state") == "waiting_for_approval")
        #expect(outcome.value(at: "approval", "expires_at") == rows.first.map { .number(JSONNumber($0.expiresAt.milliseconds)) })
        #expect(rows.map(\.state) == [.pending])
        #expect(outcome.handle == rows.first.map { OperationHandle($0.command).text })
        #expect(await world.index.entries.count == 1)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A step over a payload whose class needs a step (`moderation`) is stored with the prepared command shown though
    /// the body wrote `.hidden`; over a `converse` payload it keeps what the body wrote.
    @Test func stepOverAStepClassPayloadIsStoredShown() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)

        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("moderation"), line: 1), for: AccessWorld.peer())
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 2), for: AccessWorld.peer())
        let rows = await world.steps.store.all
        var displays: [PreparedCommandDisplay] = []
        for row in rows {
            displays.append(try await Self.body(of: row).step.preparedCommand)
        }

        #expect(displays == [.shown, .hidden])
        await world.finish()
    }

    /// A second identical call while the step is pending joins it: one row, the same handle, nothing submitted.
    @Test func repeatedCallJoinsThePendingStep() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)

        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 1), for: AccessWorld.peer())
        let second = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 2), for: AccessWorld.peer())

        #expect(await world.steps.store.all.count == 1)
        #expect(first.handle == second.handle)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A stored step posts one `fab1.a.step` notice (2.7, 4.7) naming the step, its account, the client's measured name
    /// and the step's activation token, so the sheet opens from it; a retry that joins the step posts no second one.
    @Test func storedStepPostsItsNoticeOnceWithItsActivationToken() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)

        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 1), for: AccessWorld.peer())
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 2), for: AccessWorld.peer())
        let row = try #require(await world.steps.store.all.first)
        let token = StepSealer.activationToken(of: row.id, keys: try await FixedKeys().keys(for: row.account))
        await world.finish()

        #expect(
            world.notices.posted == [
                .step(AccessStepNotice(step: row.id, account: AccessWorld.aliceKey, client: "Test Client", token: try ActivationToken(bytes: token)))
            ])
    }

    /// Once the user allows the step and the allow check passes, reading the operation submits the sealed command once,
    /// under the step-derived `CommandID` with the call's `.agentAccess` origin, and the step is done; reading it again
    /// submits nothing more.
    @Test func allowedStepIsSubmittedOnceUnderItsStepsCommand() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        let row = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(row, .allowed)

        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        let again = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        #expect(read.state == "queued")
        #expect(again.state == "queued")
        #expect(world.alice.submitted.map(\.id) == [row.command])
        #expect(world.alice.submitted.first?.origin == .agentAccess(AgentAccessOrigin(client: AccessWorld.client, tool: row.tool, arguments: row.arguments)))
        #expect(await world.steps.store.all.map(\.state) == [.done])
        await world.finish()
    }

    /// An Allow covers the step row the person was shown (P-1): a step under `client_request_id` X is allowed and
    /// sent; its row then goes (trimmed, `agent.sqlite` recreated, or deleted) and the inbox no longer holds its command
    /// (intent retention passed). A call with X and other arguments derives the same step id and stores a new row; the
    /// old Allow does not answer it, so it waits and nothing is sent. The same arguments after the row went ask again
    /// too, since the new row lapses at another instant. Only an Allow for the new row sends it (the breach: the stored
    /// Allow named only the step id, so the second call was sent with no ask).
    @Test(arguments: ["b", "a"])
    func allowForOneRowNeverAnswersAnotherStoredUnderTheSameRequestID(label: String) async throws {
        let world = CommandWorld()
        let server = try Self.server(world)
        world.steps.clock.set(.known(ServerInstant(milliseconds: 1_800_000_000_000)))
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.requested("X", label: "a")), for: AccessWorld.peer())
        let allowed = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(allowed, .allowed)
        try await server.settleSteps()
        let sentBefore = world.alice.submitted.map(\.id)
        await world.steps.store.remove(allowed.id)
        world.alice.forget(allowed.command)
        world.steps.clock.advance(by: .seconds(8 * 24 * 60 * 60))

        _ = await server.callTool(try AccessWorld.call("step_probe", Self.requested("X", label: label)), for: AccessWorld.peer())
        try await server.settleSteps()
        let again = try #require(await world.steps.store.all.first)
        let sentWithoutAnAsk = world.alice.submitted.map(\.id)
        world.steps.answers.answer(again, .allowed)
        try await server.settleSteps()

        #expect(sentBefore == [allowed.command])
        #expect(again.id == allowed.id)
        #expect(again.state == .pending)
        #expect(sentWithoutAnAsk == [allowed.command])
        #expect(world.alice.submitted.map(\.id) == [allowed.command, again.command])
        #expect(await world.steps.store.all.map(\.state) == [.done])
        await world.finish()
    }

    /// The arguments of a step probe over `converse` under `client_request_id` `request`.
    private static func requested(_ request: String, label: String) -> String {
        #"{"payload":"converse","label":"\#(label)","client_request_id":"\#(request)","wait_seconds":0}"#
    }

    /// An Allow given while no call waits is acted on by the step runner's pass: the command is submitted once and the
    /// step is done, and a second pass submits nothing more.
    @Test func stepRunnerSubmitsAnAllowedStepWithNoCallWaiting() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let row = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(row, .allowed)

        try await server.settleSteps()
        try await server.settleSteps()

        #expect(world.alice.submitted.map(\.id) == [row.command])
        #expect(await world.steps.store.all.map(\.state) == [.done])
        await world.finish()
    }

    /// Don't Allow reports the operation cancelled and submits nothing.
    @Test func refusedStepIsCancelledAndSubmitsNothing() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        world.steps.answers.answer(try #require(await world.steps.store.all.first), .refused)

        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        #expect(read.state == "cancelled")
        #expect(read.value(at: "approval", "state") == "refused_by_user")
        #expect(world.alice.submitted.isEmpty)
        #expect(await world.steps.store.all.map(\.state) == [.refused])
        await world.finish()
    }

    /// A step allowed after its client was revoked, after its grant was narrowed below the payload's class, or while
    /// the grant set does not authenticate against its anchor is withdrawn by the allow check and submits nothing.
    @Test(arguments: ["revoked", "narrowed", "unverified"])
    func allowedStepAfterAccessChangedSubmitsNothing(change: String) async throws {
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        let row = try #require(await world.steps.store.all.first)
        switch change {
        case "revoked": world.steps.grants.set(.notGranted, client: AccessWorld.client, account: AccessWorld.aliceKey)
        case "narrowed":
            world.steps.grants.set(
                .granted(StepGrantView(scope: .read, consentedClasses: [.read], generation: 2)), client: AccessWorld.client, account: AccessWorld.aliceKey)
        default: world.steps.grants.set(.anchorUnverified, client: AccessWorld.client, account: AccessWorld.aliceKey)
        }
        world.steps.answers.answer(row, .allowed)

        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        #expect(read.state == "cancelled")
        #expect(world.alice.submitted.isEmpty)
        #expect(await world.steps.store.all.map(\.state) == [.withdrawn])
        await world.finish()
    }

    /// A change of agent access withdraws every open step the allow check now refuses, so a later Allow submits
    /// nothing.
    @Test func accessChangeWithdrawsTheRevokedClientsSteps() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        world.steps.grants.set(.notGranted, client: AccessWorld.client, account: AccessWorld.aliceKey)

        try await server.accessChanged()
        let states = await world.steps.store.all.map(\.state)
        world.steps.answers.answer(try #require(await world.steps.store.all.first), .allowed)
        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        #expect(states == [.withdrawn])
        #expect(read.state == "cancelled")
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// The cancel route withdraws a pending step with no step of its own: the report is cancelled, the row withdrawn,
    /// and a later Allow submits nothing.
    @Test func cancelRouteWithdrawsAPendingStep() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)

        let cancelled = await server.callTool(try AccessWorld.call("cancel_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        world.steps.answers.answer(try #require(await world.steps.store.all.first), .allowed)
        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        #expect(cancelled.state == "cancelled")
        #expect(read.state == "cancelled")
        #expect(await world.steps.store.all.map(\.state) == [.withdrawn])
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// An allowed step of a `needsConsent` kind is the app's to submit: the agent submits nothing and the step stays
    /// allowed; once the app's command is in the inbox, the agent's step runner marks the step done.
    @Test func consentedKindIsLeftToTheApp() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("consented")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        let row = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(row, .allowed)

        let waiting = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        let stateBefore = await world.steps.store.all.map(\.state)
        world.alice.insert(
            OperationRecord(
                command: row.command, kind: ConsentedProbe.kind,
                origin: .agentAccess(AgentAccessOrigin(client: AccessWorld.client, tool: row.tool, arguments: row.arguments)), payload: nil, status: .queued))
        try await server.settleSteps()
        let submitted = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        #expect(waiting.state == "waiting")
        #expect(stateBefore == [.allowed])
        #expect(submitted.state == "queued")
        #expect(await world.steps.store.all.map(\.state) == [.done])
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A step past its 24 hours on the homeserver's clock expires unanswered and submits nothing.
    @Test func stepExpiresAfterADayOnTheServersClock() async throws {
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        world.steps.clock.advance(by: .seconds(24 * 60 * 60))
        world.steps.answers.answer(try #require(await world.steps.store.all.first), .allowed)

        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        #expect(read.state == "cancelled")
        #expect(read.value(at: "approval", "state") == "approval_timed_out")
        #expect(await world.steps.store.all.map(\.state) == [.expired])
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }
}
