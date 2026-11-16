import FabricAPI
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

/// Fabric-side steps through the dispatcher (agent access 4.6, 4.7, 5.9 step 14, AA-T6's step legs and AA-T10's step
/// legs): a step plan stores its step and submits nothing; a step over a step-class payload is stored shown; a repeated
/// call joins the pending step; an allowed step is submitted once under its step-derived command, after the allow
/// check; a refused or withdrawn one submits nothing; a step's `requestState` re-reads the stored answer without
/// planning again; a legacy URL elicitation gets a fresh id mapped to its step and completes on its own session however
/// the step ends.
@Suite(.scratchDirectory)
struct StepPlanTests {
    /// Alice's grant under Read and Send, every class consented.
    private static let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .readAndSend)

    /// A server with the step probe and the framework's operation tools, for a client whose step URLs render as
    /// `urls` says, with the allow check reading alice's grant.
    private static func server(_ world: CommandWorld, urls: StepURLRendering = .refusesCustomSchemes) throws -> AccessServer {
        world.steps.grants.grant(grant)
        let client = try #require(ApprovedClient(key: AccessWorld.client, grants: [grant], name: "Test Client", stepURLs: urls))
        return world.server(
            try AccessCatalog.production().adding(
                try AccessCatalog {
                    StepProbe.self
                    StepProbeTwin.self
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
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let outcome = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let rows = await world.steps.store.all

        // Assert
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
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("moderation"), line: 1), for: AccessWorld.peer())
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 2), for: AccessWorld.peer())
        let rows = await world.steps.store.all
        var displays: [PreparedCommandDisplay] = []
        for row in rows {
            displays.append(try await Self.body(of: row).step.preparedCommand)
        }

        // Assert
        #expect(displays == [.shown, .hidden])
        await world.finish()
    }

    /// A second identical call while the step is pending joins it: one row, the same handle, nothing submitted.
    @Test func repeatedCallJoinsThePendingStep() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 1), for: AccessWorld.peer())
        let second = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 2), for: AccessWorld.peer())

        // Assert
        #expect(await world.steps.store.all.count == 1)
        #expect(first.handle == second.handle)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A stored step posts one `fab1.a.step` notice (2.7, 4.7) naming the step, its account, the client's measured name
    /// and the step's activation token, so the sheet opens from it; a retry that joins the step posts no second one.
    @Test func storedStepPostsItsNoticeOnceWithItsActivationToken() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 1), for: AccessWorld.peer())
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), line: 2), for: AccessWorld.peer())
        let row = try #require(await world.steps.store.all.first)
        let token = StepSealer.activationToken(of: row.id, keys: try await FixedKeys().keys(for: row.account))
        await world.finish()

        // Assert
        #expect(
            world.notices.posted == [
                .step(AccessStepNotice(step: row.id, account: AccessWorld.aliceKey, client: "Test Client", token: try ActivationToken(bytes: token)))
            ])
    }

    /// Once the user allows the step and the allow check passes, reading the operation submits the sealed command once,
    /// under the step-derived `CommandID` with the call's `.agentAccess` origin, and the step is done; reading it again
    /// submits nothing more.
    @Test func allowedStepIsSubmittedOnceUnderItsStepsCommand() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        let row = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(row, .allowed)

        // Act
        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        let again = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        // Assert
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
        // Arrange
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

        // Act
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.requested("X", label: label)), for: AccessWorld.peer())
        try await server.settleSteps()
        let again = try #require(await world.steps.store.all.first)
        let sentWithoutAnAsk = world.alice.submitted.map(\.id)
        world.steps.answers.answer(again, .allowed)
        try await server.settleSteps()

        // Assert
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
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        _ = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let row = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(row, .allowed)

        // Act
        try await server.settleSteps()
        try await server.settleSteps()

        // Assert
        #expect(world.alice.submitted.map(\.id) == [row.command])
        #expect(await world.steps.store.all.map(\.state) == [.done])
        await world.finish()
    }

    /// Don't Allow reports the operation cancelled and submits nothing.
    @Test func refusedStepIsCancelledAndSubmitsNothing() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        world.steps.answers.answer(try #require(await world.steps.store.all.first), .refused)

        // Act
        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        // Assert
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
        // Arrange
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

        // Act
        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        // Assert
        #expect(read.state == "cancelled")
        #expect(world.alice.submitted.isEmpty)
        #expect(await world.steps.store.all.map(\.state) == [.withdrawn])
        await world.finish()
    }

    /// A change of agent access withdraws every open step the allow check now refuses, so a later Allow submits
    /// nothing.
    @Test func accessChangeWithdrawsTheRevokedClientsSteps() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        world.steps.grants.set(.notGranted, client: AccessWorld.client, account: AccessWorld.aliceKey)

        // Act
        try await server.accessChanged()
        let states = await world.steps.store.all.map(\.state)
        world.steps.answers.answer(try #require(await world.steps.store.all.first), .allowed)
        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        // Assert
        #expect(states == [.withdrawn])
        #expect(read.state == "cancelled")
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// The cancel route withdraws a pending step with no step of its own: the report is cancelled, the row withdrawn,
    /// and a later Allow submits nothing.
    @Test func cancelRouteWithdrawsAPendingStep() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)

        // Act
        let cancelled = await server.callTool(try AccessWorld.call("cancel_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        world.steps.answers.answer(try #require(await world.steps.store.all.first), .allowed)
        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        // Assert
        #expect(cancelled.state == "cancelled")
        #expect(read.state == "cancelled")
        #expect(await world.steps.store.all.map(\.state) == [.withdrawn])
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// An allowed step of a `needsConsent` kind is the app's to submit: the agent submits nothing and the step stays
    /// allowed; once the app's command is in the inbox, the agent's step runner marks the step done.
    @Test func consentedKindIsLeftToTheApp() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("consented")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        let row = try #require(await world.steps.store.all.first)
        world.steps.answers.answer(row, .allowed)

        // Act
        let waiting = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        let stateBefore = await world.steps.store.all.map(\.state)
        world.alice.insert(
            OperationRecord(
                command: row.command, kind: ConsentedProbe.kind,
                origin: .agentAccess(AgentAccessOrigin(client: AccessWorld.client, tool: row.tool, arguments: row.arguments)), payload: nil, status: .queued))
        try await server.settleSteps()
        let submitted = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        // Assert
        #expect(waiting.state == "waiting")
        #expect(stateBefore == [.allowed])
        #expect(submitted.state == "queued")
        #expect(await world.steps.store.all.map(\.state) == [.done])
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A step past its 24 hours on the homeserver's clock expires unanswered and submits nothing.
    @Test func stepExpiresAfterADayOnTheServersClock() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse")), for: AccessWorld.peer())
        let handle = try #require(first.handle)
        world.steps.clock.advance(by: .seconds(24 * 60 * 60))
        world.steps.answers.answer(try #require(await world.steps.store.all.first), .allowed)

        // Act
        let read = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())

        // Assert
        #expect(read.state == "cancelled")
        #expect(read.value(at: "approval", "state") == "approval_timed_out")
        #expect(await world.steps.store.all.map(\.state) == [.expired])
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// For a client recorded as opening custom-scheme URLs, a modern request that declared URL elicitation gets one URL
    /// request naming the step, with a `requestState`; the retry with that state re-reads the stored step (pending,
    /// then refused) and never plans again.
    @Test func stepRequestStateReReadsTheStoredAnswer() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world, urls: .opensCustomSchemes)
        let asked = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.modernEliciting), for: AccessWorld.peer())
        }
        let state = try #require(asked.requestState)
        let row = try #require(await world.steps.store.all.first)
        let accept = ["step": #"{"action":"accept"}"#]

        // Act
        let pending = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(
                try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.modernEliciting, line: 2, requestState: state, responses: accept),
                for: AccessWorld.peer())
        }
        world.steps.answers.answer(row, .refused)
        let refused = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(
                try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.modernEliciting, line: 3, requestState: state, responses: accept),
                for: AccessWorld.peer())
        }

        // Assert
        guard case .url(_, let url, _)? = asked.inputRequests.first?.request else {
            Issue.record("no URL request")
            return
        }
        #expect(url.hasPrefix("x-fabric-open:agents/step/\(row.id.hex)?token="))
        #expect(pending.state == "waiting")
        #expect(refused.state == "cancelled")
        #expect(world.trace.entries(startingWith: "body").count == 1)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A step's `requestState` replayed with other arguments does not re-read that step: the call plans again, stores
    /// its own step and answers with a URL naming that new step.
    @Test func stepRequestStateWithOtherArgumentsDoesNotReReadTheStep() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world, urls: .opensCustomSchemes)
        let asked = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.modernEliciting), for: AccessWorld.peer())
        }
        let state = try #require(asked.requestState)
        let first = try #require(await world.steps.store.all.first)

        // Act
        let replayed = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(
                try AccessWorld.call(
                    "step_probe", Self.arguments("converse", label: "b"), peer: AccessWorld.modernEliciting, line: 2, requestState: state,
                    responses: ["step": #"{"action":"accept"}"#]), for: AccessWorld.peer())
        }

        // Assert
        let rows = await world.steps.store.all
        #expect(world.trace.entries(startingWith: "body").count == 2)
        #expect(rows.count == 2)
        #expect(rows.last?.id != first.id)
        #expect(Self.stepURL(of: replayed)?.contains(first.id.hex) == false)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// A step's `requestState` presented to another tool with the same arguments does not re-read that step: the other
    /// tool plans, stores its own step and answers with a URL naming that new step.
    @Test func stepRequestStateOnAnotherToolDoesNotReReadTheStep() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world, urls: .opensCustomSchemes)
        let asked = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.modernEliciting), for: AccessWorld.peer())
        }
        let state = try #require(asked.requestState)
        let first = try #require(await world.steps.store.all.first)

        // Act
        let otherTool = try await StepTrace.$current.withValue(world.trace) {
            await server.callTool(
                try AccessWorld.call(
                    "step_probe_twin", Self.arguments("converse"), peer: AccessWorld.modernEliciting, line: 2, requestState: state,
                    responses: ["step": #"{"action":"accept"}"#]), for: AccessWorld.peer())
        }

        // Assert
        let rows = await world.steps.store.all
        #expect(world.trace.entries(startingWith: "body").count == 2)
        #expect(rows.map(\.tool.rawValue) == ["step_probe", "step_probe_twin"])
        #expect(Self.stepURL(of: otherTool)?.contains(first.id.hex) == false)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }

    /// The URL of an outcome's step request, or `nil` when it asked none.
    private static func stepURL(of outcome: CallOutcome) -> String? {
        guard case .url(_, let url, _)? = outcome.inputRequests.first?.request else {
            return nil
        }
        return url
    }

    /// A client not recorded as opening custom-scheme URLs gets the complete waiting report even when its request
    /// declared URL elicitation.
    @Test func urlRouteIsOffForAClientNotRecorded() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        let outcome = await server.callTool(
            try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.modernEliciting), for: AccessWorld.peer())

        // Assert
        #expect(outcome.requestState == nil)
        #expect(outcome.state == "waiting")
        await world.finish()
    }

    /// The `elicitationId` of an outcome's step request, or `nil` when it asked none.
    private static func elicitationID(of outcome: CallOutcome) -> String? {
        guard case .url(_, _, let id)? = outcome.inputRequests.first?.request else {
            return nil
        }
        return id
    }

    /// Every change `feed` holds now, read to its end without waiting. The reader's task is cancelled, so it takes the
    /// buffered changes and then ends the stream where it would otherwise park; it gets the same changes whether the
    /// cancellation lands before its first read or while it waits. A step's completions are yielded before the call
    /// that answered the step returns, so a missing or extra completion shows as a wrong count, never as a hang.
    private static func drained(_ feed: TrackedStream<ServerChange>) async -> [ServerChange] {
        let reader = Task {
            var changes: [ServerChange] = []
            for await change in feed {
                changes.append(change)
            }
            return changes
        }
        reader.cancel()
        return await reader.value
    }

    /// How a step with legacy URL elicitations ends, each a way the `StepElicitations` contract calls answered or
    /// closed.
    enum StepEnding: CaseIterable, Sendable {
        /// The user chose Allow, and `get_operation` settles the step and submits its command.
        case allowedThenRead
        /// The user chose Don't Allow, and `get_operation` settles the step.
        case refusedThenRead
        /// The caller cancelled the operation through `cancel_operation`.
        case cancelled
        /// The client was revoked and the agent was told its access changed.
        case accessRevoked

        /// The step's state once it ended this way.
        var finalState: StepState {
            switch self {
            case .allowedThenRead: .done
            case .refusedThenRead: .refused
            case .cancelled, .accessRevoked: .withdrawn
            }
        }

        /// The commands the agent submitted once the step `row` ended this way: its own command for Allow, none
        /// otherwise.
        func submitted(for row: AccessStepRow) -> [CommandID] {
            switch self {
            case .allowedThenRead: [row.command]
            case .refusedThenRead, .cancelled, .accessRevoked: []
            }
        }
    }

    /// Ends the step `row` as `ending` says, through the server's routes.
    private static func end(_ ending: StepEnding, _ row: AccessStepRow, on server: AccessServer, in world: CommandWorld) async throws {
        let handle = OperationHandle(row.command).text
        switch ending {
        case .allowedThenRead:
            world.steps.answers.answer(row, .allowed)
            _ = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        case .refusedThenRead:
            world.steps.answers.answer(row, .refused)
            _ = await server.callTool(try AccessWorld.call("get_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        case .cancelled:
            _ = await server.callTool(try AccessWorld.call("cancel_operation", #"{"operation":"\#(handle)"}"#), for: AccessWorld.peer())
        case .accessRevoked:
            world.steps.grants.set(.notGranted, client: AccessWorld.client, account: AccessWorld.aliceKey)
            try await server.accessChanged()
        }
    }

    /// Three identical calls over 2025-11-25 sessions that declared URL elicitation, two on connection 1 and one on
    /// connection 2, all join one step, and each `elicitation/create` gets its own fresh `elicitationId`, the repeat on
    /// the same connection included; each id maps to the step on the connection that received it and on no other.
    /// However the step ends (allowed and read, refused and read, cancelled, or withdrawn by a change of access), each
    /// connection's change feed carries `elicitationCompleted` for exactly its own ids, each once, no id stays mapped,
    /// and only the allowed step submits its command, once.
    @Test(arguments: StepEnding.allCases)
    func legacyURLElicitationsGetFreshIdsMappedToTheirStep(ending: StepEnding) async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world, urls: .opensCustomSchemes)
        let interest = ChangeInterest(lists: [], resources: .every)
        let feedOne = await server.changes(for: AccessWorld.peer(connection: 1), interest: interest)
        let feedTwo = await server.changes(for: AccessWorld.peer(connection: 2), interest: interest)
        let elicitations = world.steps.elicitations

        // Act
        let firstOnOne = await server.callTool(
            try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.legacyEliciting, line: 1), for: AccessWorld.peer(connection: 1))
        let secondOnOne = await server.callTool(
            try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.legacyEliciting, line: 2), for: AccessWorld.peer(connection: 1))
        let onTwo = await server.callTool(
            try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.legacyEliciting, line: 3), for: AccessWorld.peer(connection: 2))
        let idsOnOne = [firstOnOne, secondOnOne].compactMap(Self.elicitationID(of:))
        let idsOnTwo = [onTwo].compactMap(Self.elicitationID(of:))
        let rows = await world.steps.store.all
        let row = try #require(rows.first)
        var stepsOnOne: [StepID?] = []
        var stepsOnTwo: [StepID?] = []
        for id in idsOnOne + idsOnTwo {
            stepsOnOne.append(await elicitations.step(of: id, on: 1))
            stepsOnTwo.append(await elicitations.step(of: id, on: 2))
        }
        try await Self.end(ending, row, on: server, in: world)
        let completedOnOne = await Self.drained(feedOne)
        let completedOnTwo = await Self.drained(feedTwo)
        let mappedAfter = await elicitations.mappedCount
        let statesAfter = await world.steps.store.all.map(\.state)

        // Assert
        #expect(rows.count == 1)
        #expect(idsOnOne.count == 2)
        #expect(idsOnTwo.count == 1)
        #expect(Set(idsOnOne + idsOnTwo).count == 3)
        #expect(stepsOnOne == [row.id, row.id, nil])
        #expect(stepsOnTwo == [nil, nil, row.id])
        #expect(completedOnOne.count == 2)
        #expect(Set(completedOnOne) == Set(idsOnOne.map { ServerChange.elicitationCompleted(elicitationId: $0) }))
        #expect(completedOnTwo == idsOnTwo.map { ServerChange.elicitationCompleted(elicitationId: $0) })
        #expect(mappedAfter == 0)
        #expect(statesAfter == [ending.finalState])
        #expect(world.alice.submitted.map(\.id) == ending.submitted(for: row))
        await world.finish()
    }

    /// The gateway's withdrawal of a step completes the step's legacy URL elicitations itself, before anything reads
    /// the step again: the cancel route reads its report back (and settles) only after the withdrawal, so the sessions
    /// are told at the withdrawal whatever that read does. Each connection's feed holds exactly its own id, once, and
    /// no id stays mapped.
    @Test func withdrawingAStepCompletesItsLegacyElicitationsBeforeAnyRead() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world, urls: .opensCustomSchemes)
        let interest = ChangeInterest(lists: [], resources: .every)
        let feedOne = await server.changes(for: AccessWorld.peer(connection: 1), interest: interest)
        let feedTwo = await server.changes(for: AccessWorld.peer(connection: 2), interest: interest)
        let onOne = await server.callTool(
            try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.legacyEliciting, line: 1), for: AccessWorld.peer(connection: 1))
        let onTwo = await server.callTool(
            try AccessWorld.call("step_probe", Self.arguments("converse"), peer: AccessWorld.legacyEliciting, line: 2), for: AccessWorld.peer(connection: 2))
        let idOnOne = try #require(Self.elicitationID(of: onOne))
        let idOnTwo = try #require(Self.elicitationID(of: onTwo))
        let row = try #require(await world.steps.store.all.first)

        // Act
        let named = try await world.gateway.withdrawStep(row.command, client: AccessWorld.client)
        let completedOnOne = await Self.drained(feedOne)
        let completedOnTwo = await Self.drained(feedTwo)
        let mappedAfter = await world.steps.elicitations.mappedCount
        let statesAfter = await world.steps.store.all.map(\.state)

        // Assert
        #expect(named)
        #expect(statesAfter == [.withdrawn])
        #expect(completedOnOne == [.elicitationCompleted(elicitationId: idOnOne)])
        #expect(completedOnTwo == [.elicitationCompleted(elicitationId: idOnTwo)])
        #expect(mappedAfter == 0)
        #expect(world.alice.submitted.isEmpty)
        await world.finish()
    }
}
