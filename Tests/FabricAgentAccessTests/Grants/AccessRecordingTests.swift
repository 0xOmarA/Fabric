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
import FabricWork
import Testing

/// Step 2's unapproved half, step 5's daily quotas and step 16's activity rows through `AccessServer.callTool` (agent
/// access 4.4, 5.9, 11, 12.1): an unapproved call takes the unapproved bucket first, records its request at most once
/// per 10 minutes and answers its request code; a submission charges the tool's daily quota on the resolved account;
/// every call, refused at any step or run, records exactly one activity row.
@Suite(.scratchDirectory)
struct AccessRecordingTests {
    /// The probe tools and the framework's test tools.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog {
            ConverseProbe.self
            NoArguments.self
            NameLength.self
            GatedRoomRead.self
            ProbeReader.self
        }
    }

    /// A room whose name needs power 50, where alice has 0.
    private static let strict = try! RoomId("!strict:example.org")

    /// A server whose `approved` principal holds `scope` on alice's first account, whose server has `account`'s facts.
    private static func server(
        _ world: CommandWorld, scope: AccessScope = .readAndSend, account: AccountCapabilities = AccessWorld.member()
    ) throws -> AccessServer {
        world.server(
            try catalog(), standings: ["approved": AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: scope)])],
            facts: FixedFacts(
                accounts: [AccessWorld.aliceKey: account],
                rooms: [
                    AccessWorld.room: try AccessWorld.joined(levels: #"{"users":{"@alice:example.org":100}}"#),
                    Self.strict: try AccessWorld.joined(levels: #"{"events":{"m.room.name":50}}"#),
                ]))
    }

    /// A converse probe call named `request` running `plan`.
    private static func converse(_ request: String, plan: String, line: UInt64 = 1) throws -> ToolCall {
        try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"\#(plan)","label":"a","client_request_id":"\#(request)","wait_seconds":0}"#,
            line: line)
    }

    /// A converse probe call named `request` that sends one command.
    private static func converse(_ request: String, line: UInt64 = 1) throws -> ToolCall {
        try converse(request, plan: "acts_converse", line: line)
    }

    /// AA-T9's `client_not_approved` leg: the first unapproved call records the request row (the measured identity and
    /// the declared name) and answers its code; a call within 10 minutes answers the same code with no write; one 10
    /// minutes later refreshes the row once.
    @Test func unapprovedCallRecordsItsRequestOnceAndAnswersItsCode() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = CommandWorld(time: time)
        let server = try Self.server(world)
        let client = AccessWorld.measured()
        let call = try AccessWorld.call("no_arguments", "{}")

        // Act
        let first = await server.callTool(call, for: AccessWorld.measuredPeer(client))
        await time.advance(by: .seconds(599))
        let second = await server.callTool(call, for: AccessWorld.measuredPeer(client))
        await time.advance(by: .seconds(1))
        let third = await server.callTool(call, for: AccessWorld.measuredPeer(client))
        let writes = world.requests.recorded

        // Assert
        guard case .recorded(let fields) = writes.first else {
            Issue.record("no request row was recorded: \(writes)")
            return
        }
        #expect(writes == [.recorded(fields), .touched(client.key)])
        #expect(fields.identity.key == client.key)
        #expect(fields.identity.displayName == "measured")
        #expect([first, second, third].map { $0.errorMember("request_code") } == Array(repeating: .string(fields.code.text), count: 3))
        #expect(first.errorCode == "client_not_approved")
        await world.finish()
    }

    /// The unapproved bucket is taken before anything else: a connection's sixth call within a minute is
    /// `rate_limited` and records nothing more; with four connections spending their bursts, the shared bucket's
    /// twentieth token is the last one.
    @Test func unapprovedBucketIsTakenFirst() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let call = try AccessWorld.call("no_arguments", "{}")
        let client = AccessWorld.measured()

        // Act
        var codes: [String?] = []
        for _ in 0..<6 {
            codes.append(await server.callTool(call, for: AccessWorld.measuredPeer(client, connection: 1)).errorCode)
        }
        for connection in 2...4 {
            for _ in 0..<5 {
                codes.append(await server.callTool(call, for: AccessWorld.measuredPeer(client, connection: connection)).errorCode)
            }
        }
        let sharedEdge = await server.callTool(call, for: AccessWorld.measuredPeer(client, connection: 5)).errorCode

        // Assert
        #expect(Array(codes.prefix(6)) == Array(repeating: "client_not_approved", count: 5) + ["rate_limited"])
        #expect(codes.dropFirst(6).allSatisfy { $0 == "client_not_approved" })
        #expect(sharedEdge == "rate_limited")
        #expect(world.requests.recorded.count == 1)
        await world.finish()
    }

    /// An unapproved client's refusals write at most once per 10 minutes (4.4 step 2, 11; AA-S1): its first refusal is
    /// written at once with count 1; the next four within the minute, and the bucket's refusal after them, write
    /// nothing; the first refusal 10 minutes later writes the four and itself as one count of 5. The bucket's refusal
    /// is not counted at all.
    @Test func unapprovedRefusalsWriteAtMostOncePerTenMinutes() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = CommandWorld(time: time)
        let server = try Self.server(world)
        let client = AccessWorld.measured()
        let call = try AccessWorld.call("no_arguments", "{}")
        var codes: [String?] = []
        for _ in 0..<6 {
            codes.append(await server.callTool(call, for: AccessWorld.measuredPeer(client)).errorCode)
        }
        let writesWithinTheMinute = world.calls.refusals
        await time.advance(by: .seconds(600))

        // Act
        let later = await server.callTool(call, for: AccessWorld.measuredPeer(client))

        // Assert
        #expect(codes == Array(repeating: "client_not_approved", count: 5) + ["rate_limited"])
        #expect(later.errorCode == "client_not_approved")
        #expect(writesWithinTheMinute.map { $0.map(\.count) } == [[1]])
        #expect(world.calls.refusals.map { $0.map(\.count) } == [[1], [5]])
        #expect(world.calls.refusals.flatMap { $0 }.allSatisfy { $0.client == client.key && $0.code == "client_not_approved" })
        #expect(world.calls.recorded.isEmpty)
        await world.finish()
    }

    /// A denied client's refusals take no bucket and write at most once per 10 minutes too: its first refusal is
    /// written at once; the calls of two tools after it within 10 minutes write nothing; the first call 10 minutes later
    /// writes each tool's count in one write.
    @Test func deniedRefusalsWriteAtMostOncePerTenMinutes() async throws {
        // Arrange
        let time = ManualTimeSource()
        let world = CommandWorld(time: time)
        let denied = try ClientKey(bytes: Array(repeating: 7, count: 16))
        let server = world.server(try Self.catalog(), standings: ["denied": .denied(denied)], facts: FixedFacts(accounts: [:], rooms: [:]))
        let plain = try AccessWorld.call("no_arguments", "{}")
        let named = try AccessWorld.call("name_length", #"{"name":"a"}"#)
        _ = await server.callTool(plain, for: AccessWorld.peer("denied"))
        for _ in 0..<20 {
            _ = await server.callTool(plain, for: AccessWorld.peer("denied"))
            _ = await server.callTool(named, for: AccessWorld.peer("denied"))
        }
        let writesWithinTenMinutes = world.calls.refusals.count
        await time.advance(by: .seconds(600))

        // Act
        let later = await server.callTool(plain, for: AccessWorld.peer("denied"))

        // Assert
        #expect(later.errorCode == "client_denied")
        #expect(writesWithinTenMinutes == 1)
        #expect(world.calls.refusals.map { $0.map(\.tool) } == [["no_arguments"], ["name_length", "no_arguments"]])
        #expect(world.calls.refusals.map { $0.map(\.count) } == [[1], [20, 21]])
        #expect(world.calls.recorded.isEmpty)
        await world.finish()
    }

    /// Step 5's daily quota, charged with the account at submission: the tool's class is charged once per submitted
    /// call on the resolved account, and the call past the quota is `rate_limited` with nothing submitted.
    @Test func submissionChargesTheDailyQuotaOfItsAccount() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        world.quotas.limit(.send, to: 1)

        // Act
        let first = await server.callTool(try Self.converse("msg-1"), for: AccessWorld.peer())
        let second = await server.callTool(try Self.converse("msg-2", line: 2), for: AccessWorld.peer())

        // Assert
        #expect(first.state == "queued")
        #expect(second.errorCode == "rate_limited")
        #expect(world.alice.submitted.count == 1)
        #expect(world.quotas.used(.send, client: AccessWorld.client, account: AccessWorld.aliceKey) == 1)
        await world.finish()
    }

    /// The quota is charged when a command is submitted (12.1, CR-W12-108): a retry under the same `client_request_id`
    /// joins its operation without a second charge, so it still answers the operation once the day's quota is spent.
    @Test func retriedCallThatJoinsItsOperationIsNotChargedAgain() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        world.quotas.limit(.send, to: 1)

        // Act
        let first = await server.callTool(try Self.converse("msg-1"), for: AccessWorld.peer())
        let retry = await server.callTool(try Self.converse("msg-1", line: 2), for: AccessWorld.peer())

        // Assert
        #expect(first.state == "queued")
        #expect(retry.state == "queued")
        #expect(world.alice.submitted.count == 1)
        #expect(world.quotas.used(.send, client: AccessWorld.client, account: AccessWorld.aliceKey) == 1)
        await world.finish()
    }

    /// If one of a command's charges is refused nothing is submitted, so nothing is charged (5.4): with the day's new
    /// conversations spent, a call needing one is `rate_limited` and its tool's `send` quota stays as it was.
    @Test func refusedExtraChargeLeavesTheClassQuotaUncharged() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        world.quotas.limit(.newConversation, to: 0)

        // Act
        let refused = await server.callTool(try Self.converse("msg-1", plan: "charged"), for: AccessWorld.peer())

        // Assert
        #expect(refused.errorCode == "rate_limited")
        #expect(world.alice.submitted.isEmpty)
        #expect(world.quotas.used(.send, client: AccessWorld.client, account: AccessWorld.aliceKey) == 0)
        await world.finish()
    }

    /// AA-T10's activity leg after step 5: a refusal at the account gate (step 7), the room gate (step 10) and the
    /// day's quota (step 14) each records one listed row `refused`, as 11 lists refused calls; a call that ran and
    /// failed (an invalid argument at step 6) records one row `failed`.
    @Test func everyStepsRefusalRecordsOneRow() async throws {
        // Arrange
        let world = CommandWorld()
        let managed = AccessWorld.member(ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["displayname"])))
        let server = try Self.server(world)
        let gated = try Self.server(world, account: managed)
        world.quotas.limit(.send, to: 0)

        // Act
        _ = await server.callTool(try AccessWorld.call("name_length", #"{"name":"seventeen letters"}"#), for: AccessWorld.peer())
        _ = await gated.callTool(try AccessWorld.call("gated_room_read", #"{"conversation":"!design:example.org"}"#), for: AccessWorld.peer())
        _ = await server.callTool(try AccessWorld.call("gated_room_read", #"{"conversation":"!strict:example.org"}"#), for: AccessWorld.peer())
        _ = await server.callTool(try Self.converse("msg-1"), for: AccessWorld.peer())
        let rows = world.calls.recorded

        // Assert
        #expect(rows.map(\.tool) == ["name_length", "gated_room_read", "gated_room_read", "probe_converse"])
        #expect(rows.map(\.counting) == [.listed, .listed, .listed, .listed])
        #expect(
            rows.map(\.outcome) == [
                .failed(code: "invalid_argument"), .refused(code: "not_supported"), .refused(code: "not_permitted_in_conversation"),
                .refused(code: "rate_limited"),
            ])
        #expect(rows.dropFirst().allSatisfy { $0.facts.account == AccessWorld.aliceKey })
        await world.finish()
    }

    /// AA-T10's activity leg: a refusal at each step records exactly one row (an unapproved client's counted, account-
    /// less, through the refusal counts; a scope refusal listed), a successful read is counted, and a submitted command
    /// is listed with its account and operation.
    @Test func everyCallRecordsOneActivityRow() async throws {
        // Arrange
        let world = CommandWorld()
        let readOnly = try Self.server(world, scope: .read)
        let readAndSend = try Self.server(world)

        // Act
        _ = await readOnly.callTool(try AccessWorld.call("no_arguments", "{}"), for: AccessWorld.measuredPeer())
        _ = await readOnly.callTool(try Self.converse("msg-1"), for: AccessWorld.peer())
        _ = await readOnly.callTool(try AccessWorld.call("no_arguments", "{}"), for: AccessWorld.peer())
        _ = await readAndSend.callTool(try Self.converse("msg-2"), for: AccessWorld.peer())
        let rows = world.calls.recorded
        let submitted = try #require(world.alice.submitted.first?.id)

        // Assert
        #expect(world.calls.refusals.map { $0.map(\.tool) } == [["no_arguments"]])
        #expect(world.calls.refusals.flatMap { $0.map(\.code) } == ["client_not_approved"])
        #expect(rows.map(\.tool) == ["probe_converse", "no_arguments", "probe_converse"])
        #expect(rows.map(\.counting) == [.listed, .counted, .listed])
        // The submitted command answered `queued` (no wait), so its row says it is in progress, never Done before it is.
        #expect(rows.map(\.outcome) == [.refused(code: "scope_insufficient"), .counted, .inProgress])
        #expect(rows[2].facts.account == AccessWorld.aliceKey)
        #expect(rows[2].facts.operation == submitted)
        await world.finish()
    }

    /// A read that acted through its raised scope changed something (11): it gets its own row with the operation it
    /// submitted, while the same tool called without acting, raised or not, is only counted; a raised submission the
    /// gateway refuses is a failure, which is listed too.
    @Test func readThatActedThroughItsRaisedScopeIsListedWithItsOperation() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)

        // Act
        _ = await server.callTool(try AccessWorld.call("probe_reader", #"{"mark":false,"submit":"nothing"}"#), for: AccessWorld.peer())
        _ = await server.callTool(try AccessWorld.call("probe_reader", #"{"mark":true,"submit":"nothing"}"#), for: AccessWorld.peer())
        _ = await server.callTool(try AccessWorld.call("probe_reader", #"{"mark":true,"submit":"raised_converse"}"#), for: AccessWorld.peer())
        _ = await server.callTool(try AccessWorld.call("probe_reader", #"{"mark":true,"submit":"raised_membership"}"#), for: AccessWorld.peer())
        let rows = world.calls.recorded
        let submitted = try #require(world.alice.submitted.first?.id)

        // Assert
        #expect(rows.map(\.counting) == [.counted, .counted, .listed, .listed])
        #expect(rows.map(\.outcome) == [.counted, .counted, .succeeded, .failed(code: "internal_fault")])
        #expect(rows[2].facts.operation == submitted)
        #expect(rows[3].facts.operation == nil)
        await world.finish()
    }
}
