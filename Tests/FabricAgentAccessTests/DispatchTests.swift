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
            DisplayNameAccounts.self
            CheckedAccounts.self
            GrantedAccounts.self
        }
    }

    /// Capabilities of a server that manages display names, so the display-name gate fails there.
    private static let managed = AccessWorld.member(
        ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["displayname"])))

    /// Grants of `scope` and `workScope` on alice's two accounts, the facts of each account, and rooms seen alike by
    /// both unless `roomsByAccount` says otherwise.
    private static func twoAccounts(
        scope: AccessScope = .read, workScope: AccessScope = .read, work: AccountCapabilities = AccessWorld.member(),
        main: AccountCapabilities = AccessWorld.member(), roomsByAccount: [AccountKey: [RoomId: RoomCapabilities]] = [:]
    ) throws -> AccessServer {
        AccessWorld.server(
            try catalog(),
            standing: AccessWorld.approved([
                AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: scope),
                AccessWorld.grant(AccessWorld.aliceWork, key: AccessWorld.aliceWorkKey, scope: workScope),
            ]),
            facts: FixedFacts(
                accounts: [AccessWorld.aliceKey: main, AccessWorld.aliceWorkKey: work],
                rooms: [AccessWorld.room: try AccessWorld.joined(levels: aliceAdmin)], roomsByAccount: roomsByAccount))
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
        let unapproved = await server.callTool(call, for: AccessWorld.measuredPeer())
        let stranger = await server.callTool(call, for: AccessWorld.peer("stranger"))

        // Assert
        #expect(unapproved.errorCode == "client_not_approved")
        #expect(unapproved.errorMember("retryable") == .bool(true))
        guard case .string(let code)? = unapproved.errorMember("request_code"), let request = RequestCode(code) else {
            Issue.record("no request code")
            return
        }
        #expect(unapproved.body?.content.first == .text(ToolError.clientNotApproved(request).message))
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

    /// A pending wait holds no execution slot (8.5, 12.2: waits not counted): with eight waits pending on each of eight
    /// connections, as many as both in-flight bounds hold, another call on one of those connections and one on a ninth
    /// connection both run, and the waits still answer once released.
    @Test func pendingWaitsTakeNoExecutionSlot() async throws {
        // Arrange
        let key: Int64 = 9_003
        let server = AccessWorld.server(
            try AccessCatalog {
                HeldWait.self
                NoArguments.self
            },
            standing: AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)]),
            facts: FixedFacts(accounts: [:], rooms: [:]))
        let wait = try AccessWorld.call("held_wait", #"{"key":9003}"#)
        let quick = try AccessWorld.call("no_arguments", "{}")
        let connections = AccessServer.maximumInFlight / AccessServer.maximumInFlightPerConnection
        let waits = (0..<AccessServer.maximumInFlight).map { index in
            Task { await server.callTool(wait, for: AccessWorld.peer(connection: index % connections + 1)) }
        }
        await CallLatches.shared.held(AccessServer.maximumInFlight, under: key)

        // Act
        let sameConnection = await server.callTool(quick, for: AccessWorld.peer(connection: 1))
        let otherConnection = await server.callTool(quick, for: AccessWorld.peer(connection: connections + 1))
        await CallLatches.shared.release(key)
        var answered: [CallOutcome] = []
        for wait in waits {
            answered.append(await wait.value)
        }

        // Assert
        #expect(sameConnection.body?.status == .success)
        #expect(otherConnection.body?.status == .success)
        #expect(answered.allSatisfy { $0.body?.status == .success })
    }

    /// Sixty-four calls in flight from eight clients, eight on each one's connection, fill the process's bound (each
    /// client within its own connection bound and read bucket): a call from a ninth client, which holds none, is `busy`
    /// before its body runs; once they finish, it runs.
    @Test func sixtyFifthCallInFlightInTheProcessIsBusy() async throws {
        // Arrange
        let key: Int64 = 9_002
        let clients = AccessServer.maximumInFlight / AccessServer.maximumInFlightPerConnection + 1
        var standings: [String: ClientStanding] = [:]
        for index in 0..<clients {
            let client = ClientKey(sha256Digest: Array(repeating: UInt8(index + 10), count: 32))
            let grant = AccessGrant(
                client: client, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .read, consentedClasses: [.read],
                generation: 1)
            standings["client\(index)"] = ApprovedClient(key: client, grants: [grant], name: "Test Client").map(ClientStanding.approved) ?? .notApproved(client)
        }
        let server = CommandWorld().server(
            try AccessCatalog {
                HeldCall.self
                NoArguments.self
            }, standings: standings, facts: FixedFacts(accounts: [:], rooms: [:]))
        let held = try AccessWorld.call("held_call", #"{"key":9002}"#)
        let quick = try AccessWorld.call("no_arguments", "{}")
        let calls = (0..<AccessServer.maximumInFlight).map { index in
            let client = index % (clients - 1)
            return Task { await server.callTool(held, for: AccessWorld.peer("client\(client)", connection: client + 1)) }
        }
        await CallLatches.shared.held(AccessServer.maximumInFlight, under: key)
        let ninth = AccessWorld.peer("client\(clients - 1)", connection: clients)

        // Act
        let beyond = await server.callTool(quick, for: ninth)
        await CallLatches.shared.release(key)
        var finished: [CallOutcome] = []
        for call in calls {
            finished.append(await call.value)
        }
        let after = await server.callTool(quick, for: ninth)

        // Assert
        #expect(beyond.errorCode == "busy")
        #expect(beyond.errorMember("retryable") == .bool(true))
        #expect(finished.allSatisfy { $0.body?.status == .success })
        #expect(after.body?.status == .success)
    }

    /// Where the work server manages display names, the listing offers `gated_room_read` on alice's first account
    /// only, with `account` optional; a call that leaves `account` out, as that schema allows, runs there instead of
    /// asking to choose, and a call naming the work account is refused with the fact that kept it off the listing.
    @Test func omittedAccountResolvesToTheOnlyAccountTheListingOffers() async throws {
        // Arrange
        let server = try Self.twoAccounts(work: Self.managed)

        // Act
        let listing = try await server.listTools(for: AccessWorld.peer(), page: ListPage(cursor: nil))
        let unnamed = await server.callTool(
            try AccessWorld.call("gated_room_read", #"{"conversation":"!design:example.org"}"#), for: AccessWorld.peer())
        let work = await server.callTool(
            try AccessWorld.call("gated_room_read", #"{"conversation":"!design:example.org","account":"@alice:work.example.org"}"#),
            for: AccessWorld.peer())

        // Assert
        let gated = listing.tools.first { $0.name == "gated_room_read" }
        guard case .object(let schema)? = gated?.inputSchema, case .object(let properties)? = schema["properties"],
            case .object(let account)? = properties["account"]
        else {
            Issue.record("gated_room_read is not listed with an account property")
            return
        }
        #expect(account["enum"] == ["@alice:example.org"])
        #expect(unnamed.body?.structured == ["room": "!design:example.org"])
        #expect(work.errorCode == "not_supported")
        #expect(work.errorMember("fact") == .string("capability:m.profile_fields"))
    }

    /// A tool with no account field acts under the accounts that offer it: with the work server managing display
    /// names, only alice's first account; when neither offers it, the call is refused with the fact rather than run.
    @Test func toolWithoutAnAccountFieldActsOnlyUnderTheAccountsThatOfferIt() async throws {
        // Arrange
        let oneOffers = try Self.twoAccounts(work: Self.managed)
        let noneOffers = try Self.twoAccounts(work: Self.managed, main: Self.managed)
        let call = try AccessWorld.call("display_name_accounts", "{}")

        // Act
        let narrowed = await oneOffers.callTool(call, for: AccessWorld.peer())
        let refused = await noneOffers.callTool(call, for: AccessWorld.peer())

        // Assert
        #expect(narrowed.body?.structured == ["accounts": ["@alice:example.org"]])
        #expect(refused.errorCode == "not_supported")
        #expect(refused.errorMember("fact") == .string("capability:m.profile_fields"))
    }

    /// A tool with no account gate needs no account fact, so an account whose facts cannot be read still offers it:
    /// with facts for alice only, a call naming bob runs on bob's grant, and a tool with no account field acts under
    /// both accounts, bob's grant among them.
    @Test func ungatedToolActsOnAnAccountWhoseFactsCannotBeRead() async throws {
        // Arrange
        let server = AccessWorld.server(
            try Self.catalog(), standing: AccessWorld.aliceAndBob,
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member()], rooms: [:]))

        // Act
        let named = await server.callTool(
            try AccessWorld.call("name_length", #"{"name":"Bob","account":"@bob:example.org"}"#), for: AccessWorld.peer())
        let unnamed = await server.callTool(try AccessWorld.call("granted_accounts", "{}"), for: AccessWorld.peer())

        // Assert
        #expect(named.body?.structured == ["length": 3, "account": "@bob:example.org"])
        #expect(unnamed.body?.structured == ["accounts": ["@alice:example.org", "@bob:example.org"]])
    }

    /// A tool whose only account gate sits under `.when` is offered without reading the accounts' facts: with facts for
    /// alice only, `checked_accounts` with `checked` false acts under both accounts, bob's among them, and with
    /// `checked` true step 9 reads bob's facts and refuses the call with the read's error, `account_unavailable`.
    @Test func conditionalAccountGateActsOnAnAccountWhoseFactsCannotBeReadUntilItsConditionHolds() async throws {
        // Arrange
        let server = AccessWorld.server(
            try Self.catalog(), standing: AccessWorld.aliceAndBob,
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member()], rooms: [:]))

        // Act
        let unchecked = await server.callTool(try AccessWorld.call("checked_accounts", #"{"checked":false}"#), for: AccessWorld.peer())
        let checked = await server.callTool(try AccessWorld.call("checked_accounts", #"{"checked":true}"#), for: AccessWorld.peer())

        // Assert
        #expect(unchecked.body?.structured == ["accounts": ["@alice:example.org", "@bob:example.org"]])
        #expect(checked.errorCode == "account_unavailable")
        #expect(checked.errorMember("retryable") == .bool(true))
        #expect(checked.errorMember("fact") == nil)
    }

    /// An account gate that applies only to some input is checked under every account a tool with no account field
    /// acts under: listing offers `checked_accounts` on both accounts, and with `checked` true the work account's
    /// managed display names refuse the call, though alice's first account comes first and allows it.
    @Test func conditionalAccountGateHoldsUnderEveryAccountTheCallActsUnder() async throws {
        // Arrange
        let server = try Self.twoAccounts(work: Self.managed)

        // Act
        let unchecked = await server.callTool(try AccessWorld.call("checked_accounts", #"{"checked":false}"#), for: AccessWorld.peer())
        let checked = await server.callTool(try AccessWorld.call("checked_accounts", #"{"checked":true}"#), for: AccessWorld.peer())

        // Assert
        #expect(unchecked.body?.structured == ["accounts": ["@alice:example.org", "@alice:work.example.org"]])
        #expect(checked.errorCode == "not_supported")
        #expect(checked.errorMember("fact") == .string("capability:m.profile_fields"))
    }

    /// A raising argument is decided on the grant of the account the call names: with alice's first account Read Only
    /// and the work account Read and Send, `mark_as_read` naming the first is `scope_insufficient` although the other
    /// grant holds the raised scope, and naming the work account runs.
    @Test func raisingArgumentIsDecidedOnTheNamedAccountsGrant() async throws {
        // Arrange
        let server = try Self.twoAccounts(scope: .read, workScope: .readAndSend)
        let call = { (account: String) throws in
            try AccessWorld.call(
                "gated_room_read", #"{"conversation":"!design:example.org","mark_as_read":true,"account":"\#(account)"}"#)
        }

        // Act
        let readOnly = await server.callTool(try call("@alice:example.org"), for: AccessWorld.peer())
        let readAndSend = await server.callTool(try call("@alice:work.example.org"), for: AccessWorld.peer())

        // Assert
        #expect(readOnly.errorCode == "scope_insufficient")
        #expect(readAndSend.body?.structured == ["room": "!design:example.org"])
    }

    /// A room gate reads the room through the named account's resolver: in the same room alice's first account may
    /// rename it and the work account, at power 0 where renaming needs 50, may not.
    @Test func roomGateReadsTheRoomThroughTheNamedAccountsResolver() async throws {
        // Arrange
        let server = try Self.twoAccounts(roomsByAccount: [
            AccessWorld.aliceKey: [AccessWorld.room: try AccessWorld.joined(levels: Self.aliceAdmin)],
            AccessWorld.aliceWorkKey: [AccessWorld.room: try AccessWorld.joined(levels: #"{"events":{"m.room.name":50}}"#)],
        ])
        let call = { (account: String) throws in
            try AccessWorld.call("gated_room_read", #"{"conversation":"!design:example.org","account":"\#(account)"}"#)
        }

        // Act
        let main = await server.callTool(try call("@alice:example.org"), for: AccessWorld.peer())
        let work = await server.callTool(try call("@alice:work.example.org"), for: AccessWorld.peer())

        // Assert
        #expect(main.body?.structured == ["room": "!design:example.org"])
        #expect(work.errorCode == "not_permitted_in_conversation")
        #expect(work.errorMember("fact") == .string("power:m.room.name:50/0"))
    }
}
