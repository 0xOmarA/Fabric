import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The dispatch pipeline of agent access 5.9 through `AccessServer.callTool`: each step's refusal is the typed error
/// of 10.2 before the body runs, and a call that passes them all runs the body with what the steps resolved.
@Suite(.scratchDirectory)
struct DispatchTests {
    /// The catalog of the framework's test tools.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog {
            NameLength.self
            GatedRoomRead.self
            NoArguments.self
        }
    }

    /// One Read and Send grant on alice's first account, whose server lets her set her display name and where she has
    /// joined the room with power to rename it.
    private static func oneAccount(scope: AccessScope = .readAndSend, levels: String = Self.aliceAdmin) throws -> AccessServer {
        AccessWorld.server(
            try catalog(), standing: AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: scope)]),
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member()], rooms: [AccessWorld.room: try AccessWorld.joined(levels: levels)]))
    }

    /// Power levels that make alice an admin (an empty content leaves her at 0 under `state_default` 50).
    private static let aliceAdmin = #"{"users":{"@alice:example.org":100}}"#

    /// Both of alice's accounts, Read Only.
    private static func twoAccounts() throws -> AccessServer {
        AccessWorld.server(
            try catalog(),
            standing: AccessWorld.approved([
                AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read),
                AccessWorld.grant(AccessWorld.aliceWork, key: AccessWorld.aliceWorkKey, scope: .read),
            ]),
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member(), AccessWorld.aliceWorkKey: AccessWorld.member()], rooms: [:]))
    }

    /// A name no tool has is a JSON-RPC `-32602`, never a tool result.
    @Test func unknownToolNameIsAnInvalidParamsFault() async throws {
        // Arrange
        let server = try Self.oneAccount()

        // Act
        let outcome = await server.callTool(try AccessWorld.call("no_such_tool", "{}"), for: AccessWorld.peer())

        // Assert
        guard case .fault(let fault) = outcome else {
            Issue.record("expected a fault, got \(outcome)")
            return
        }
        #expect(fault.code == .invalidParams)
    }

    /// A measured client with no grant is told it is not approved, retryably, with the code first in the text; an
    /// unmeasured one is unidentifiable; neither reaches the body.
    @Test func unapprovedAndUnidentifiableClientsAreRefusedBeforeTheBody() async throws {
        // Arrange
        let server = AccessWorld.server(
            try Self.catalog(), standing: .notApproved(AccessWorld.client), facts: FixedFacts(accounts: [:], rooms: [:]))
        let call = try AccessWorld.call("no_arguments", "{}")

        // Act
        let unapproved = await server.callTool(call, for: AccessWorld.peer())
        let stranger = await server.callTool(call, for: AccessWorld.peer("stranger"))

        // Assert
        #expect(unapproved.errorCode == "client_not_approved")
        #expect(unapproved.errorMember("retryable") == .bool(true))
        #expect(unapproved.body?.content.first == .text(ToolError.clientNotApproved.message))
        #expect(unapproved.body?.structured == nil)
        #expect(stranger.errorCode == "client_unidentifiable")
    }

    /// An argument outside its rule is `invalid_argument` with its JSON Pointer path and the rule's name; a misspelt
    /// argument is refused by name, never ignored.
    @Test func argumentsOutsideTheirShapeAreInvalidWithTheirPath() async throws {
        // Arrange
        let server = try Self.oneAccount()

        // Act
        let tooLong = await server.callTool(try AccessWorld.call("name_length", #"{"name":"seventeen letters"}"#), for: AccessWorld.peer())
        let misspelt = await server.callTool(try AccessWorld.call("name_length", #"{"nmae":"Bob"}"#), for: AccessWorld.peer())

        // Assert
        #expect(tooLong.errorCode == "invalid_argument")
        #expect(tooLong.errorMember("path") == .string("/name"))
        #expect(tooLong.body?.content.first == .text("invalid_argument: The argument at /name breaks the rule length. Fix it and call again."))
        #expect(misspelt.errorCode == "invalid_argument")
        #expect(misspelt.errorMember("path") == .string("/nmae"))
    }

    /// With one account the account argument may be left out; the body sees the decoded input and the resolved
    /// account, and the result is the output's compact JSON in both the text block and the structured content.
    @Test func callWithOneAccountResolvesItAndRunsTheBody() async throws {
        // Arrange
        let server = try Self.oneAccount()

        // Act
        let outcome = await server.callTool(try AccessWorld.call("name_length", #"{"name":"Bob"}"#), for: AccessWorld.peer())

        // Assert
        let expected: JSONValue = ["length": 3, "account": "@alice:example.org"]
        #expect(outcome.body?.status == .success)
        #expect(outcome.body?.structured == expected)
        #expect(outcome.body?.content == [.text(String(decoding: expected.encoded(), as: UTF8.self))])
    }

    /// With several accounts, leaving the account out answers `account_required` listing them; naming one the client
    /// holds no grant for answers `account_not_found`; naming a granted one runs on it.
    @Test func callsWithSeveralAccountsNameOneOrAreAskedTo() async throws {
        // Arrange
        let server = try Self.twoAccounts()

        // Act
        let unnamed = await server.callTool(try AccessWorld.call("name_length", #"{"name":"Bob"}"#), for: AccessWorld.peer())
        let foreign = await server.callTool(
            try AccessWorld.call("name_length", #"{"name":"Bob","account":"@mallory:example.org"}"#), for: AccessWorld.peer())
        let named = await server.callTool(
            try AccessWorld.call("name_length", #"{"name":"Bob","account":"@alice:work.example.org"}"#), for: AccessWorld.peer())

        // Assert
        #expect(unnamed.errorCode == "account_required")
        #expect(unnamed.errorMember("choices") == ["@alice:example.org", "@alice:work.example.org"])
        #expect(foreign.errorCode == "account_not_found")
        #expect(named.body?.structured == ["length": 3, "account": "@alice:work.example.org"])
    }

    /// A tool without an account field covers every granted account.
    @Test func toolWithoutAnAccountFieldCoversEveryGrantedAccount() async throws {
        // Arrange
        let server = try Self.twoAccounts()

        // Act
        let outcome = await server.callTool(try AccessWorld.call("no_arguments", "{}"), for: AccessWorld.peer())

        // Assert
        #expect(outcome.body?.structured == ["accounts": 2])
    }

    /// An account gate the server refuses answers `not_supported` naming the refusing fact, before the body runs.
    @Test func accountGateTheServerRefusesIsNotSupportedNamingTheFact() async throws {
        // Arrange
        let managed = AccessWorld.member(ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["displayname"])))
        let server = AccessWorld.server(
            try Self.catalog(),
            standing: AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)]),
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: managed], rooms: [AccessWorld.room: try AccessWorld.joined(levels: "{}")]))

        // Act
        let outcome = await server.callTool(
            try AccessWorld.call("gated_room_read", #"{"conversation":"!design:example.org"}"#), for: AccessWorld.peer())

        // Assert
        #expect(outcome.errorCode == "not_supported")
        #expect(outcome.errorMember("fact") == .string("capability:m.profile_fields"))
    }

    /// Room gates: a room the grant cannot see is `conversation_not_found`; a room alice has left is
    /// `not_in_conversation`; a room whose name needs 50 when she has 0 is `not_permitted_in_conversation` with both
    /// levels in the fact; a room she may rename runs the body on the room the gate resolved.
    @Test func roomGatesRefuseWithTheRoomsFactsOrHandTheBodyTheCheckedRoom() async throws {
        // Arrange
        let left = try RoomId("!left:example.org")
        let strict = try RoomId("!strict:example.org")
        let server = AccessWorld.server(
            try Self.catalog(),
            standing: AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)]),
            facts: FixedFacts(
                accounts: [AccessWorld.aliceKey: AccessWorld.member()],
                rooms: [
                    AccessWorld.room: try AccessWorld.joined(levels: Self.aliceAdmin),
                    left: try AccessWorld.joined(levels: Self.aliceAdmin, membership: .notJoined(.left)),
                    strict: try AccessWorld.joined(levels: #"{"events":{"m.room.name":50}}"#),
                ]))
        let call = { (room: String) throws in try AccessWorld.call("gated_room_read", #"{"conversation":"\#(room)"}"#) }

        // Act
        let unknown = await server.callTool(try call("!elsewhere:example.org"), for: AccessWorld.peer())
        let notJoined = await server.callTool(try call(left.rawValue), for: AccessWorld.peer())
        let belowLevel = await server.callTool(try call(strict.rawValue), for: AccessWorld.peer())
        let allowed = await server.callTool(try call(AccessWorld.room.rawValue), for: AccessWorld.peer())

        // Assert
        #expect(unknown.errorCode == "conversation_not_found")
        #expect(notJoined.errorCode == "not_in_conversation")
        #expect(belowLevel.errorCode == "not_permitted_in_conversation")
        #expect(belowLevel.errorMember("fact") == .string("power:m.room.name:50/0"))
        #expect(allowed.body?.structured == ["room": "!design:example.org"])
    }

    /// A raising argument needs the raised scope: under Read Only, `mark_as_read: true` is `scope_insufficient` while
    /// the same call with it false runs; under Read and Send both run.
    @Test func raisingArgumentNeedsTheRaisedScope() async throws {
        // Arrange
        let readOnly = try Self.oneAccount(scope: .read)
        let readAndSend = try Self.oneAccount(scope: .readAndSend)
        let raising = try AccessWorld.call("gated_room_read", #"{"conversation":"!design:example.org","mark_as_read":true}"#)
        let plain = try AccessWorld.call("gated_room_read", #"{"conversation":"!design:example.org","mark_as_read":false}"#)

        // Act
        let refused = await readOnly.callTool(raising, for: AccessWorld.peer())
        let ranPlain = await readOnly.callTool(plain, for: AccessWorld.peer())
        let ranRaised = await readAndSend.callTool(raising, for: AccessWorld.peer())

        // Assert
        #expect(refused.errorCode == "scope_insufficient")
        #expect(ranPlain.body?.status == .success)
        #expect(ranRaised.body?.status == .success)
    }

    /// The `read` bucket grants a burst of 60 calls; the 61st is `rate_limited` with `retry_after_seconds: 1` (one
    /// token takes 100 ms at 600 a minute, rounded up), still refused 99 manual milliseconds later, and runs once the
    /// 100th has passed.
    @Test func readBucketRefusesTheCallAfterItsBurstUntilATokenIsBack() async throws {
        // Arrange
        let time = ManualTimeSource()
        let server = AccessWorld.server(
            try Self.catalog(), standing: AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)]),
            facts: FixedFacts(accounts: [:], rooms: [:]), time: time)
        let call = try AccessWorld.call("no_arguments", "{}")
        for _ in 0..<60 {
            _ = await server.callTool(call, for: AccessWorld.peer())
        }

        // Act
        let refused = await server.callTool(call, for: AccessWorld.peer())
        await time.advance(by: .milliseconds(99))
        let early = await server.callTool(call, for: AccessWorld.peer())
        await time.advance(by: .milliseconds(1))
        let onTime = await server.callTool(call, for: AccessWorld.peer())

        // Assert
        #expect(refused.errorCode == "rate_limited")
        #expect(refused.errorMember("retry_after_seconds") == .number(JSONNumber(1)))
        #expect(early.errorCode == "rate_limited")
        #expect(onTime.body?.status == .success)
    }

    /// Eight calls in flight on one connection fill its bound: a ninth there is `busy`, retryable, before its body
    /// runs, while a call on another connection runs; once the eight finish, the connection takes calls again.
    @Test func ninthCallInFlightOnAConnectionIsBusy() async throws {
        // Arrange
        let key: Int64 = 9_001
        let server = AccessWorld.server(
            try AccessCatalog {
                HeldCall.self
                NoArguments.self
            },
            standing: AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)]),
            facts: FixedFacts(accounts: [:], rooms: [:]))
        let held = try AccessWorld.call("held_call", #"{"key":9001}"#)
        let quick = try AccessWorld.call("no_arguments", "{}")
        let calls = (0..<AccessServer.maximumInFlightPerConnection).map { _ in
            Task { await server.callTool(held, for: AccessWorld.peer(connection: 1)) }
        }
        await CallLatches.shared.held(AccessServer.maximumInFlightPerConnection, under: key)

        // Act
        let ninth = await server.callTool(quick, for: AccessWorld.peer(connection: 1))
        let elsewhere = await server.callTool(quick, for: AccessWorld.peer(connection: 2))
        await CallLatches.shared.release(key)
        var finished: [CallOutcome] = []
        for call in calls {
            finished.append(await call.value)
        }
        let after = await server.callTool(quick, for: AccessWorld.peer(connection: 1))

        // Assert
        #expect(ninth.errorCode == "busy")
        #expect(ninth.errorMember("retryable") == .bool(true))
        #expect(elsewhere.body?.status == .success)
        #expect(finished.allSatisfy { $0.body?.status == .success })
        #expect(after.body?.status == .success)
    }
}
