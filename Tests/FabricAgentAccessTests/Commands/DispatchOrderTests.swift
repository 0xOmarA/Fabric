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
import FabricTestTime
import FabricWork
import Testing

/// AA-T10 `dispatcherRunsItsStepsInOrder` for what W12.7b builds (agent access 5.9): the recording doubles see the
/// steps of a call in order (the account fact of step 9, the room of step 10, the assertion of step 12, the body of
/// step 13, the index row and submission of step 14, the assertion's end before the follow-up, which holds none, and
/// the assertion again around the report), and a refusal
/// at each step leaves every later step unrun; a refusal at step 6 or 7 has read no account fact.
@Suite(.scratchDirectory)
struct DispatchOrderTests {
    /// A server with the ordered probe and the gated reader for `standing`.
    private static func server(_ world: CommandWorld, standing: ClientStanding) throws -> AccessServer {
        world.server(
            try AccessCatalog {
                OrderedProbe.self
                GatedRoomRead.self
            }, standings: ["approved": standing], facts: try AccessWorld.joinedFacts())
    }

    /// The call of the ordered probe with `extra` arguments.
    private static func ordered(_ extra: String = "") throws -> ToolCall {
        try AccessWorld.call("ordered_probe", #"{"conversation":"!design:example.org","label":"a","wait_seconds":0\#(extra)}"#)
    }

    /// A call that passes every step runs them in order: the offering's fact (step 8, the call names no account), the
    /// account gate's fact, the room, the assertion, the plan, the gateway's lookup of the command's name, the index row,
    /// the submission, the assertion's end, the follow-up, and the assertion again around the report.
    @Test func callThatPassesRunsEveryStepInOrder() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world, standing: AccessWorld.sender)

        // Act
        let outcome = await StepTrace.$current.withValue(world.trace) {
            await server.callTool(try! Self.ordered(), for: AccessWorld.peer())
        }

        // Assert
        #expect(outcome.state == "queued")
        #expect(
            world.trace.all == [
                "facts @alice:example.org", "facts @alice:example.org", "room", "begin agentAccessCall", "body", "lookup", "index ordered_probe",
                "submit test.probe", "end agentAccessCall", "lookup", "begin agentAccessCall", "end agentAccessCall",
            ])
        await world.finish()
    }

    /// A refusal at each step leaves every later step unrun: step 1 (unknown tool) and step 2 (unidentified client)
    /// record nothing; step 3 (scope) nothing; step 6 (a bad argument) nothing; step 8 (an account not granted)
    /// nothing; step 9 (the account's facts cannot be read) only the reads of steps 8 and 9; step 10 (the room unknown) those and
    /// the room; none begins the assertion, runs the body or reaches the gateway.
    @Test func refusalAtEachStepLeavesEveryLaterStepUnrun() async throws {
        // Arrange
        let readOnly = AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)])
        let unreadable = FixedFacts(accounts: [:], rooms: [:])
        let cases: [(name: String, standing: ClientStanding, facts: FixedFacts?, call: ToolCall, code: String?, trace: [String])] = [
            ("step 1", AccessWorld.sender, nil, try AccessWorld.call("no_such_tool", "{}"), nil, []),
            ("step 2", .unidentifiable, nil, try Self.ordered(), "client_unidentifiable", []),
            ("step 3", readOnly, nil, try Self.ordered(), "scope_insufficient", []),
            ("step 6", AccessWorld.sender, nil, try Self.ordered(#","label":"""#), "invalid_argument", []),
            ("step 8", AccessWorld.sender, nil, try Self.ordered(#","account":"@bob:example.org""#), "account_not_found", []),
            ("step 9", AccessWorld.sender, unreadable, try Self.ordered(), "account_unavailable", ["facts @alice:example.org", "facts @alice:example.org"]),
            (
                "step 10", AccessWorld.sender, nil,
                try AccessWorld.call("ordered_probe", #"{"conversation":"!other:example.org","label":"a","wait_seconds":0}"#), "conversation_not_found",
                ["facts @alice:example.org", "facts @alice:example.org", "room"]
            ),
        ]
        var traces: [String: [String]] = [:]
        var codes: [String: String?] = [:]

        // Act
        for refusal in cases {
            let world = CommandWorld()
            let server = world.server(
                try AccessCatalog {
                    OrderedProbe.self
                    GatedRoomRead.self
                }, standings: ["approved": refusal.standing], facts: try refusal.facts ?? AccessWorld.joinedFacts())
            let outcome = await StepTrace.$current.withValue(world.trace) { await server.callTool(refusal.call, for: AccessWorld.peer()) }
            traces[refusal.name] = world.trace.all
            codes[refusal.name] = outcome.errorCode
            await world.finish()
        }

        // Assert
        for refusal in cases {
            #expect(traces[refusal.name] == refusal.trace, "\(refusal.name)")
            #expect(codes[refusal.name] == refusal.code, "\(refusal.name)")
        }
    }

    /// A call refused at step 6 or 7 has read no account fact, though the tool's listing reads one and the call names
    /// no account: the offering read belongs to step 8.
    @Test func refusalAtStepSixOrSevenReadsNoAccountFact() async throws {
        // Arrange
        let readOnly = AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)])
        let undecodable = try AccessWorld.call("gated_room_read", #"{"conversation":7}"#)
        let raising = try AccessWorld.call("gated_room_read", #"{"conversation":"!design:example.org","mark_as_read":true}"#)
        var traces: [[String]] = []
        var codes: [String?] = []

        // Act
        for call in [undecodable, raising] {
            let world = CommandWorld()
            let server = try Self.server(world, standing: readOnly)
            codes.append(await server.callTool(call, for: AccessWorld.peer()).errorCode)
            traces.append(world.trace.all)
            await world.finish()
        }

        // Assert
        #expect(codes == ["invalid_argument", "scope_insufficient"])
        #expect(traces == [[], []])
    }

    /// A body that outlives its deadline answers `waiting_for_owner` once the deadline passes on the manual clock;
    /// the body sees cancellation, and the assertion ends with the call.
    @Test func bodyPastItsDeadlineAnswersWaitingForOwner() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = CommandWorld(time: time)
        let server = world.server(try AccessCatalog { StalledRead.self }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))
        let stalled = try AccessWorld.call("stalled_read", "{}")

        // Act
        let arrived = Arrivals.shared.count
        let call = time.activity.root("test.call") {
            let outcome = await server.callTool(stalled, for: AccessWorld.peer())
            Arrivals.shared.arrive()
            return outcome
        }
        await Arrivals.shared.reached(arrived + 1)
        await time.settle()
        await time.advance(by: .seconds(20))
        let outcome = await call.value

        // Assert
        #expect(outcome.errorCode == "waiting_for_owner")
        #expect(world.trace.entries(startingWith: "end").count == 1)
        await world.finish()
    }

    /// A read that asks the homeserver and outlives its deadline answers `server_unreachable` naming the account's
    /// own server in its error object's `ids` (the sentence names no server, agent access 4.9), not `waiting_for_owner`.
    @Test func directoryReadPastItsDeadlineNamesTheAccountsServer() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = CommandWorld(time: time)
        let server = world.server(
            try AccessCatalog { StalledDirectoryRead.self }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))
        let stalled = try AccessWorld.call("stalled_directory_read", "{}")

        // Act
        let arrived = Arrivals.shared.count
        let call = time.activity.root("test.call") {
            let outcome = await server.callTool(stalled, for: AccessWorld.peer())
            Arrivals.shared.arrive()
            return outcome
        }
        await Arrivals.shared.reached(arrived + 1)
        await time.settle()
        await time.advance(by: .seconds(8))
        let outcome = await call.value

        // Assert
        #expect(outcome.errorCode == "server_unreachable")
        #expect(outcome.body?.content == [.text("server_unreachable: The server could not be reached. Try again later.")])
        #expect(outcome.body?.meta["app.fabric/error"] == ["code": "server_unreachable", "retryable": true, "ids": ["server": "example.org"]])
        await world.finish()
    }

    /// A tool whose effect waits holds no activity assertion: step 12 begins none for it, while a read begins and ends
    /// one.
    @Test func waitHoldsNoActivityAssertion() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(
            try AccessCatalog {
                WaitingProbe.self
                NoArguments.self
            }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))

        // Act
        _ = await server.callTool(try AccessWorld.call("waiting_probe", "{}"), for: AccessWorld.peer())
        let afterWait = world.trace.all
        _ = await server.callTool(try AccessWorld.call("no_arguments", "{}", line: 2), for: AccessWorld.peer())
        let afterRead = world.trace.all
        await world.finish()

        // Assert
        #expect(afterWait == [])
        #expect(afterRead == ["begin agentAccessCall", "end agentAccessCall"])
    }

    /// A command call whose follow-up waits on the change feed holds no activity assertion while it waits: the
    /// assertion of its plan and submission has ended once the follow-up parks, and is taken again only for the
    /// report after the settling commit (5.9 step 12, 12.2).
    @Test func commandFollowUpWaitsWithNoActivityAssertionHeld() async throws {
        // Arrange
        let world = CommandWorld()
        let server = world.server(try AccessCatalog { ConverseProbe.self }, standings: ["approved": AccessWorld.sender], facts: FixedFacts(accounts: [:], rooms: [:]))
        let waiting = try AccessWorld.call("probe_converse", #"{"plan":"acts_converse","label":"a","wait_seconds":10}"#)
        let call = world.time.activity.root("test.call") {
            let outcome = await server.callTool(waiting, for: AccessWorld.peer())
            world.alice.endWaits()
            return outcome
        }

        // Act
        await world.alice.subscribers(atLeast: 1)
        await world.time.settle()
        let whileWaiting = world.trace.all
        let id = try #require(world.alice.submitted.first?.id)
        world.alice.set(id, status: .succeeded(RegisteredSuccess(kind: ProbeCommand.kind, success: ProbeSuccess(label: "sent"))))
        let outcome = await call.value

        // Assert
        #expect(whileWaiting.filter { $0.hasPrefix("begin") }.count == 1)
        #expect(whileWaiting.filter { $0.hasPrefix("end") }.count == 1)
        #expect(outcome.state == "succeeded")
        #expect(world.trace.entries(startingWith: "begin").count == 2)
        #expect(world.trace.entries(startingWith: "end").count == 2)
        await world.finish()
    }
}
