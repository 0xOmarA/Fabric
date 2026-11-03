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
    /// The probe tools.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog {
            ConverseProbe.self
            NoArguments.self
        }
    }

    /// A server whose `approved` principal holds `scope` on alice's first account.
    private static func server(_ world: CommandWorld, scope: AccessScope = .readAndSend) throws -> AccessServer {
        world.server(
            try catalog(), standings: ["approved": AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: scope)])],
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member()], rooms: [:]))
    }

    /// A converse probe call named `request`.
    private static func converse(_ request: String, line: UInt64 = 1) throws -> ToolCall {
        try AccessWorld.call(
            "probe_converse", #"{"account":"@alice:example.org","plan":"acts_converse","label":"a","client_request_id":"\#(request)","wait_seconds":0}"#,
            line: line)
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

    /// AA-T10's activity leg: a refusal at each step records exactly one row (an unapproved client's counted, account-
    /// less; a scope refusal listed), a successful read is counted, and a submitted command is listed with its account
    /// and operation.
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
        #expect(rows.map(\.tool) == ["no_arguments", "probe_converse", "no_arguments", "probe_converse"])
        #expect(rows.map(\.counting) == [.counted, .listed, .counted, .listed])
        #expect(rows.map(\.outcome) == [.refused(code: "client_not_approved"), .refused(code: "scope_insufficient"), .counted, .succeeded])
        #expect(rows[0].facts.account == nil)
        #expect(rows[3].facts.account == AccessWorld.aliceKey)
        #expect(rows[3].facts.operation == submitted)
        await world.finish()
    }
}
