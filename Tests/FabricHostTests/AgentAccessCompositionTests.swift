import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricMCPRelay
import FabricNet
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// Capability tests of agent access as it ships (agent access 2.1, 2.6, 4.3, 4.4, 11, 12.2, 17.3; CR-W12-108's "Left to
/// W12.7e"): `AgentAccess.compose` over the parts `HostAgentAccessServer` hands the host's server, with a granted or
/// requesting client reaching it over a connection, and the app's side driven through the host's control lines, which
/// call `AccessGrantWriter`. At start the catalog summary is published, `startActivityLog` drops a departed account's
/// rows and a pending Clear Activity is applied; an unapproved call records its request and posts `fab1.a.request`;
/// `approveAgentClient` approves through the writer, the change of access re-reads the grants and logs the approval
/// on the account's homeserver clock, and the approved call's row carries that clock too; an account added later gets
/// the request row signed for it; connections past the unapproved bound are closed and a closed one gives its slot
/// back; an agent command on a granted account is demanded through the host's sink; episodes switch with each
/// registering its own clock estimate; and an agent `HostMember` serving the fixture catalog lists it in pages of the
/// size that catalog names.
@Suite(.scratchDirectory)
struct AgentAccessCompositionTests {
    /// The client every test plays.
    private static let client = "claude-test"

    /// At start the catalog summary in `agent.sqlite` is the composed catalog's, the row of an account no longer
    /// registered is gone (`startActivityLog`) and a Clear Activity the app wrote before the agent started has erased
    /// the registered account's row (`AccessControlApplier.applyPending`).
    @Test func startPublishesTheSummaryStartsTheActivityLogAndAppliesAPendingClear() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "composition-start")
        let departed = try AccountKey("dddddddddddddddddddddddddddddddd")
        let stranger = try ClientKey(bytes: Array(repeating: 0xEE, count: 16))
        _ = try await world.host.environment.agentStore.appendActivity(
            ActivityRecord(client: stranger, account: departed, tool: "get_operation", outcome: .succeeded, operation: nil, at: nil))
        _ = try await world.host.environment.agentStore.appendActivity(
            ActivityRecord(client: stranger, account: world.account, tool: "get_operation", outcome: .succeeded, operation: nil, at: nil))
        let cleared = await world.send("clearAgentActivity")

        // Act
        let serving = try await world.serve()
        let summary = try await world.host.environment.agentStore.catalogSummary()
        let departedRows = try await world.host.environment.agentStore.activityCount(of: departed)
        let accountRows = try await world.host.environment.agentStore.activityCount(of: world.account)
        await world.stop(serving)

        // Assert
        #expect(cleared[member: "ok"] == true)
        #expect(summary == .published(try #require(serving.service.catalog.summary(build: world.host.environment.options.build))))
        #expect(departedRows == 0)
        #expect(accountRows == 0)
    }

    /// An unapproved call answers `client_not_approved`, records the client's request (MAC'd for the account) and posts
    /// one `fab1.a.request`; `approveAgentClient` approves it through `AccessGrantWriter`, after which the change of
    /// access logs `approved` at Read Only (`approval:approved:read`) on the account at a time of its homeserver's
    /// clock, and the client's next call is no longer refused for approval.
    @Test func unapprovedCallIsRequestedAndApprovalThroughTheWriterIsLoggedOnTheAccountsClock() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "composition-approve")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()

        // Act
        let refused = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        let requests = await world.send("probe", ["probe": "agentRequests"])
        let approved = await world.send("approveAgentClient", ["client": .string(Self.client), "scope": "read"])
        try await world.settle()
        let afterApproval = await world.send("probe", ["probe": "agentActivity"])
        let granted = await connection.call(3, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        let afterCall = await world.send("probe", ["probe": "agentActivity"])
        await world.stop(serving)

        // Assert
        #expect(String(decoding: refused.encoded(), as: UTF8.self).contains("client_not_approved"))
        #expect(!String(decoding: granted.encoded(), as: UTF8.self).contains("client_not_approved"))
        let listed = requests[member: "result"][member: "requests"]
        #expect(listed == [["client": approved[member: "result"][member: "client"], "name": .string(Self.client), "code": listed[0][member: "code"],
            "accounts": [.string(world.account.rawValue)], "damaged": false, "declaredName": "test"]])
        #expect(world.host.lines.events(named: "presenter").filter { $0[member: "category"] == "fab1.a.request" }.count == 1)
        let approval = Self.rows(afterApproval).filter { $0[member: "outcome"] == "approval:approved:read" }
        #expect(approval.count == 1)
        #expect(approval.first?[member: "account"] == .string(world.account.rawValue))
        #expect(approval.first?[member: "at"] != .null)
        let calls = Self.rows(afterCall).filter { $0[member: "tool"] == "get_operation" }.map { $0[member: "outcome"] }
        #expect(calls.count == 2)
        #expect(calls.first == "refused:client_not_approved")
        #expect(calls.last != "refused:client_not_approved")
    }

    /// A request recorded while only Alice's account was registered is signed for an account added later
    /// (`AgentStoreRequests.accountsChanged(previous:)` on `accountsChanged`): the app then lists it as verified on both.
    @Test func requestRecordedBeforeAnAccountIsAddedIsSignedForIt() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "composition-accounts")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        let before = await world.send("probe", ["probe": "agentRequests"])

        // Act
        let bob = try await world.provision("@bob:fabric.test", device: "BOBDEV")
        try await world.settle()
        let after = await world.send("probe", ["probe": "agentRequests"])
        await world.stop(serving)

        // Assert
        #expect(before[member: "result"][member: "requests"][0][member: "accounts"] == [.string(world.account.rawValue)])
        #expect(after[member: "result"][member: "requests"][0][member: "accounts"] == .array([world.account, bob].map(\.rawValue).sorted().map { .string($0) }))
    }

    /// Four connections of a client nobody approved are served and a fifth is closed with `tooManyConnections`
    /// (`ConnectionBounds.admit` chained into the server); once one of the four ends, its slot is given back
    /// (`ConnectionBounds.release`) and the next connection is served.
    @Test func unapprovedConnectionsPastTheirBoundAreClosedAndAnEndedOneGivesItsSlotBack() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "composition-bounds")
        let serving = try await world.serve()
        var open: [InProcessClient] = []
        for _ in 0..<AccessLimits.unapprovedConnections {
            let connection = serving.listener.open(clientNamed: Self.client)
            _ = await connection.initialize()
            open.append(connection)
        }

        // Act
        let fifth = serving.listener.open(clientNamed: Self.client)
        try await world.settle()
        let fifthClosed = fifth.connection.closeReason
        open[0].connection.drop()
        try await world.settle()
        let sixth = serving.listener.open(clientNamed: Self.client)
        let sixthAnswer = await sixth.initialize()
        let sixthClosed = sixth.connection.closeReason
        await world.stop(serving)

        // Assert
        #expect(open.allSatisfy { $0.connection.closeReason == nil })
        #expect(fifthClosed == .tooManyConnections)
        #expect(sixthClosed == nil)
        #expect(sixthAnswer[member: "result"] != .null)
    }

    /// Episodes switch under agent access serving a granted client (2.1; the S-IDLE-RESIDUE lease of the agent role's
    /// episodes, CR-W12-109): three times the episode's runtime quits and a new one owns Alice's account an hour later
    /// on her homeserver's clock; each new episode starts, its account context registers its own estimate in the
    /// process's clock book, and the scope change the app makes in it is logged by agent access at a time of that
    /// episode's estimate (within its hour), never unknown and never the previous episode's.
    @Test func eachEpisodeRegistersItsOwnClockForAgentAccessOverAGrantedAccount() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "composition-episodes")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        _ = await world.send("approveAgentClient", ["client": .string(Self.client), "scope": "read"])
        try await world.settle()
        let hour: Int64 = 3_600_000
        let base = MemoryHomeserver.defaultEpoch.milliseconds

        // Act
        var episode = Episode(runtime: world.runtime, running: world.running)
        var rounds: [EpisodeReading] = []
        for round in 1...3 {
            await episode.runtime.quit(.terminating)
            await episode.running.value
            await world.access.episodeEnded()
            await world.host.server.time.advance(by: .milliseconds(hour))
            episode = try await world.nextEpisode()
            let running = await world.access.episodeRunning
            let scope: JSONValue = round % 2 == 1 ? "readAndSend" : "read"
            _ = await world.send("setAgentClientScope", ["client": .string(Self.client), "scope": scope])
            try await world.settle()
            let logged = Self.rows(await world.send("probe", ["probe": "agentActivity"])).last { row in
                guard case .string(let outcome) = row[member: "outcome"] else {
                    return false
                }
                return outcome.hasPrefix("approval:")
            }
            let at: Int64? =
                if case .number(let number)? = logged?[member: "at"] { Int64(number.text) } else { nil }
            rounds.append(EpisodeReading(running: running, inItsHour: at.map { $0 >= base + Int64(round) * hour && $0 < base + Int64(round + 1) * hour } ?? false))
        }
        serving.task.cancel()
        await serving.task.value
        await episode.runtime.quit(.terminating)
        await episode.running.value
        await world.host.settleAfterQuit()

        // Assert
        #expect(rounds == Array(repeating: EpisodeReading(running: true, inItsHour: true), count: 3))
    }

    /// An agent-origin command waiting on a granted account demands it, and the demand reaches the host's standing
    /// through the sink the composition hands `AccessDemand` (`HostDemandSink`), as the agent's lifecycle receives it:
    /// the `accessDemand` probe reads nothing before the command and the account after it.
    @Test func agentCommandOnAGrantedAccountIsDemandedThroughTheHostsSink() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "composition-demand")
        let serving = try await world.serve()
        let connection = serving.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        _ = await world.send("approveAgentClient", ["client": .string(Self.client), "scope": "readAndSend"])
        try await world.settle()
        let before = await world.send("probe", ["probe": "accessDemand"])
        let origin = CommandOrigin.agentAccess(
            AgentAccessOrigin(
                client: try ClientKey(bytes: Array(repeating: 0xA1, count: 16)), tool: try CommandTag("respond_to_invite"),
                arguments: try ArgumentDigest(bytes: Array(repeating: 1, count: 32))))
        let room = try RoomId("!invited:fabric.test")
        let command = try Command(MembershipCommand(room: room, action: .leave), lane: .serial(.room(room)), origin: origin)
        let operations = try await ProcessOperationsSource(access: world.access, kinds: try AgentAccessKinds.table(), relays: AccountChangeRelays())
            .operations(for: world.account)

        // Act
        _ = try await operations.submit(command)
        try await world.settle()
        let after = await world.send("probe", ["probe": "accessDemand"])
        await world.stop(serving)

        // Assert
        #expect(before[member: "result"][member: "accounts"] == [])
        #expect(after[member: "result"][member: "accounts"] == [.string(world.account.rawValue)])
    }

    /// An approval the app writes while agent access is reading its grants at start (`AgentAccessService.run` takes the
    /// signal stream before the start-up work): the grant anchor's first read approves the client's recorded request
    /// through `approveAgentClient` and posts `agentAccessChanged` on signals that, like `DistributedProcessSignals`,
    /// reach only streams registered when posted. The signal is handled once the start-up work is done, so the
    /// approval is logged; a stream taken after the start-up work would never see it.
    @Test func accessChangePostedDuringStartUpIsHandledAfterIt() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "composition-start-race")
        let requesting = try await world.serve()
        let connection = requesting.listener.open(clientNamed: Self.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await world.settle()
        await world.stopServing(requesting)
        let signals = RegisteredOnlySignals()
        let approved = Mutex<JSONValue>(.null)

        // Act
        let serving = try await world.serve { parts in
            parts.replacing(
                grantAnchor: FirstReadHookAnchor(base: parts.grantAnchor) {
                    let answer = await world.send("approveAgentClient", ["client": .string(Self.client), "scope": "read"])
                    approved.withLock { $0 = answer }
                    signals.post(.agentAccessChanged)
                }, signals: signals)
        }
        let logged = Self.rows(await world.send("probe", ["probe": "agentActivity"])).filter { $0[member: "outcome"] == "approval:approved:read" }
        await world.stop(serving)

        // Assert
        #expect(approved.withLock { $0 }[member: "ok"] == true)
        #expect(logged.count == 1)
        #expect(logged.first?[member: "account"] == .string(world.account.rawValue))
    }

    /// A pending wait on the event hub wakes from the account relay alone (`AccessServer.journalChanged`, fed by
    /// `AccountChangeRelays` in `AgentAccessService.run`): a test-only tool waits for `message`, Alice's next
    /// `/sync` commits a message in a joined room, and once the coalescing and gather windows pass on the injected
    /// clock the call answers that one event. Nothing else signals the hub, so a relay that drops the change leaves the
    /// call pending until its 15-second timeout. The call runs in a tracked task, so settling the host also waits until
    /// the test's side has read whatever the server wrote.
    @Test func pendingWaitWakesFromTheAccountRelayAlone() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "composition-relay")
        let serving = try await world.serve { $0.replacing(catalog: HostTestTools.entries) }
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        try await world.syncs.answerNext(with: CompositionWorld.joinedRoom(next: "s2"))
        try await world.settle()
        let answered = Mutex<JSONValue?>(nil)
        let call = world.manual.activity.root("test.call") {
            let answer = await connection.call(5, "test_wait_events", "{}")
            answered.withLock { $0 = answer }
        }
        try await world.settle()
        let beforeTheMessage = answered.withLock { $0 }

        // Act
        try await world.syncs.answerNext(with: CompositionWorld.message("$relay-1", next: "s3"))
        try await world.settle()
        await world.manual.advance(by: EventHub.coalescing + EventHub.gather)
        try await world.settle()
        let answer = answered.withLock { $0 }
        await connection.connection.close(.clientExited)
        await call.value
        await world.stop(serving)

        // Assert
        #expect(beforeTheMessage == nil)
        #expect(answer?[member: "result"][member: "structuredContent"][member: "events"] == 1)
    }

    /// The daily quota of the `send` class is charged on the day of the account's homeserver clock
    /// (`AgentStoreQuotas` over the process's clock book), read back from `access_quota` in `agent.sqlite`: with
    /// Alice's server a day ahead of the process's clocks (its long poll answered at its timeout carries the new
    /// `Date`), the charge lands on the server's day and none on the day before; Bob's account, whose server has not
    /// answered yet, makes the agent ask his server for its `Date` once (`GET /versions`, CR-W12-114), and while that
    /// request fails the charge is refused with a one-second retry.
    @Test func dailyQuotaIsChargedOnTheAccountsHomeserverDay() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "composition-quota")
        let day: Int64 = 86_400_000
        await world.host.server.time.advance(by: .milliseconds(day))
        try await world.settle()
        try await world.syncs.answerNext(with: ["next_batch": "s2"])
        try await world.settle()
        let bob = try await world.provision("@bob:fabric.test", device: "BOBDEV")
        try await world.settle()
        let serving = try await world.serve { $0.replacing(catalog: HostTestTools.entries) }
        let approved = try await world.approvedConnection(on: serving, scope: "readAndSend")
        let connection = approved.client
        let serverNow = try #require(world.knownNow(on: world.account))
        let bobClock = world.knownNow(on: bob)

        // Act
        let charged = await connection.call(6, "test_quota_probe", #"{"account":"@alice:fabric.test","wait_seconds":0}"#)
        world.host.server.enqueue(.fault(.connectionLost), for: Self.versions)
        let refused = await connection.call(7, "test_quota_probe", #"{"account":"@bob:fabric.test","wait_seconds":0}"#)
        try await world.settle()
        let asked = world.host.server.exchanges(matching: Self.versions).count
        let client = approved.key
        let onServerDay = try await world.host.environment.agentStore.accessQuotaUse(client: client, account: world.account, quota: .sends, at: serverNow)
        let dayBefore = try await world.host.environment.agentStore.accessQuotaUse(
            client: client, account: world.account, quota: .sends, at: ServerInstant(milliseconds: serverNow.milliseconds - day))
        await world.stop(serving)

        // Assert
        #expect(serverNow.milliseconds >= MemoryHomeserver.defaultEpoch.milliseconds + day)
        #expect(bobClock == nil)
        #expect(charged[member: "result"][member: "isError"] != true)
        #expect(onServerDay == 1)
        #expect(dayBefore == 0)
        #expect(String(decoding: refused.encoded(), as: UTF8.self).contains("rate_limited"))
        #expect(refused[member: "result"][member: "_meta"][member: "app.fabric/error"][member: "retry_after_seconds"] == 1)
        #expect(asked == 1)
    }

    /// The client-server API's `GET /versions`, which a process asks for a homeserver's `Date` while it has none.
    static let versions = RequestPattern(.get, "/_matrix/client/versions")

    /// The fixture host's list methods page at the size its catalog names (agent access 7.1, CR-W12-112), through the
    /// host's own composition: an agent `HostMember` started with `--agent-access fixtures` serves over the listener its
    /// in-process platform supplies, and a client's `tools/list` answers the fixture catalog's first eight tools and a
    /// cursor, each cursor the next eight, and the last page the rest and none. A `HostMember` that passed production's
    /// 50, a `withFixtures` that named it, or parts that dropped the size they are given list every tool on the first
    /// page and fail here.
    @Test func fixtureCatalogListsToolsInPagesOfItsConfiguredSize() async throws {
        // Arrange
        let rig = try MemberRig(named: "composition-paging")
        let listener = TrackedAccessListener()
        let member = try await rig.start(
            .agent, as: ProcessIdentity(pid: 90_051, instance: .drawn()), options: ["--agent-access", "fixtures", "--access-port", "any"],
            accessListening: .supplied(listener))
        let run = member.time.activity.root("test.member") { await member.member.run() }
        let names = try AccessCatalog(entries: HostAccessCatalog.withFixtures.entries).descriptors.map(\.name.rawValue)
        let connection = listener.open(clientNamed: Self.client)
        _ = await connection.initialize()

        // Act
        var pages = [await connection.request(2, #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#)]
        while case .string(let cursor) = pages[pages.count - 1][member: "result"][member: "nextCursor"], pages.count <= names.count {
            let id = pages.count + 2
            pages.append(await connection.request(id, #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/list","params":{"cursor":"\#(cursor)"}}"#))
        }
        await member.member.quit()
        let ending = await run.value
        await member.settleAfterQuit()

        // Assert
        let listed = pages.map(Self.toolNames)
        #expect(member.lines.events(named: "accessListening").map { $0[member: "port"] } == [.null])
        #expect(names.count > 8)
        #expect(listed.count == (names.count + 7) / 8)
        #expect(listed.first == Array(names.prefix(8)))
        #expect(listed.dropLast().allSatisfy { $0.count == 8 })
        #expect(listed.flatMap { $0 } == names)
        #expect(pages.last?[member: "result"][member: "nextCursor"] == .null)
        #expect(ending == .quit)
    }

    /// The names of the tools a `tools/list` answer lists, in its order.
    private static func toolNames(_ answer: JSONValue) -> [String] {
        guard case .array(let tools) = answer[member: "result"][member: "tools"] else {
            return []
        }
        return tools.compactMap { tool in
            guard case .string(let name) = tool[member: "name"] else {
                return nil
            }
            return name
        }
    }

    /// The `rows` of an `agentActivity` probe's answer.
    private static func rows(_ answer: JSONValue) -> [JSONValue] {
        guard case .array(let rows) = answer[member: "result"][member: "rows"] else {
            return []
        }
        return rows
    }
}

extension JSONValue {
    /// The element `index` of an array, `.null` for anything else or past the end.
    subscript(index: Int) -> JSONValue {
        guard case .array(let elements) = self, elements.indices.contains(index) else {
            return .null
        }
        return elements[index]
    }
}

/// A composed app host whose runtime owns Alice's account after one scripted initial `/sync` (so her homeserver's clock
/// is known), with the host's control lines over its `ProcessAccess` and agent access composed from the host's own parts
/// (`HostAgentAccessServer.parts`, `AgentAccess.compose`) over a tracked listener the test opens connections on.
struct CompositionWorld {
    /// The host.
    let host: ComposedHost
    /// Its manual clocks.
    let manual: ManualTimeSource
    /// The runtime.
    let runtime: ProcessRuntime
    /// Its run.
    let running: Task<Void, Never>
    /// The process's accounts.
    let access: ProcessAccess
    /// Alice's account.
    let account: AccountKey
    /// The demand the server publishes.
    let demand: HostDemand
    /// The host's control lines.
    let controller: HostController
    /// The runtimes' `/sync` requests, answered by ordinal.
    let syncs: SyncAnswers
    /// The handle the composed server is attached to, which the control lines' probes and answers read.
    let serving: HostAccessServing
    /// The client the tests play.
    static let client = "claude-test"

    /// Starts the world on a scratch folder named `name`, its host composed from `arguments` (an app host by default).
    static func start(named name: String, arguments: [String] = HostSettleTests.manualApp) async throws -> CompositionWorld {
        let host = try await ComposedHost.build(named: name, arguments)
        let manual = try host.manual
        let runtime = try ProcessRuntime(environment: host.environment.runtime, agentStatus: host.environment.agentStatus, logouts: host.environment.logouts)
        let access = ProcessAccess(initial: runtime)
        await access.switchTo(ProcessAccess.Episode(runtime: runtime))
        let account = try await Self.provision(host, user: "@alice:fabric.test", device: "ALICEDEV")
        let running = manual.activity.root("test.runtime") { await runtime.run() }
        let syncs = SyncAnswers(server: host.server)
        try await syncs.answerNext(with: ["next_batch": "s1"])
        let demand = HostDemand()
        let serving = HostAccessServing()
        let world = CompositionWorld(
            host: host, manual: manual, runtime: runtime, running: running, access: access, account: account, demand: demand,
            controller: await host.controller(runtime: runtime, access: access, demand: demand, serving: serving), syncs: syncs, serving: serving)
        try await world.settle()
        return world
    }

    /// Composes agent access over a fresh tracked listener from the host's parts for the production catalog, its list
    /// methods paging at the size it names, as `adjust` changes them (the host's own by default), attaches it to the
    /// controller's handle as `HostAgentAccessServer.run` does, and runs it as the agent's `agent.access` task runs it,
    /// answering once its start-up work is done.
    func serve(adjusting adjust: (AgentAccessParts) -> AgentAccessParts = { $0 }) async throws -> AccessServing {
        let listener = TrackedAccessListener()
        let catalog = HostAccessCatalog.production
        let parts = try await HostAgentAccessServer.parts(
            listener: listener, rates: .standard, catalog: catalog.entries, listPageSize: catalog.listPageSize, environment: host.environment, access: access,
            demand: demand)
        let adjusted = adjust(parts)
        let service = try AgentAccess.compose(adjusted)
        serving.attach(service, kinds: adjusted.kinds)
        let task = manual.activity.root("test.access") { await service.run() }
        try await settle()
        return AccessServing(listener: listener, service: service, task: task)
    }

    /// Stops agent access only, keeping the runtime.
    func stopServing(_ serving: AccessServing) async {
        serving.task.cancel()
        await serving.task.value
    }

    /// Signs another account in, as the `provision` line does.
    func provision(_ user: String, device: String) async throws -> AccountKey {
        try await Self.provision(host, user: user, device: device)
    }

    /// Waits until the host is quiescent with only its long-poll on the wire, every exchange on it held by the server
    /// (the rest rule, `HostRestRule`).
    func settle() async throws {
        try await host.quiescence.settle(untilExchanges: nil)
    }

    /// Sends the control line `command` with `arguments` and answers its answer line; a `settle` or `advanceClock` line
    /// that answered `ok` is held to the rest rule (a breach is an issue at `sourceLocation`).
    func send(_ command: String, _ arguments: JSONValue = [:], sourceLocation: SourceLocation = #_sourceLocation) async -> JSONValue {
        let id = host.lines.nextID()
        let line: JSONValue = ["id": .number(JSONNumber(id)), "cmd": .string(command), "args": arguments]
        await controller.handle(line: String(decoding: line.encoded(), as: UTF8.self))
        let answer = host.lines.answer(to: id)
        host.rule.enforce(after: command, answered: answer, sourceLocation: sourceLocation)
        return answer
    }

    /// Stops agent access and the runtime, waits for their tasks and settles after the quit under the rest rule
    /// (`ComposedHost.settleAfterQuit`), a breach being an issue at `sourceLocation`, the test's call.
    func stop(_ serving: AccessServing, sourceLocation: SourceLocation = #_sourceLocation) async {
        serving.task.cancel()
        await serving.task.value
        await runtime.quit(.terminating)
        await running.value
        await host.settleAfterQuit(sourceLocation: sourceLocation)
    }

    /// Provisions `user` on `device` in `host`.
    private static func provision(_ host: ComposedHost, user: String, device: String) async throws -> AccountKey {
        try await HostProvisioner(environment: host.environment).provision(
            ProvisionRequest(
                user: try UserId(user), device: try DeviceId(device),
                tokens: IssuedTokens(
                    access: AccessToken("token-\(device)"), refresh: .notIssued, lifetime: TokenLifetime(milliseconds: nil),
                    issuedAt: .unknown(.notReportedByServer)),
                homeserver: try HomeserverURL(validating: ComposedHost.homeserver), policy: try ProvisionedSharingPolicy(member: nil)))
    }
}

/// One episode of a `CompositionWorld`: its runtime and its run.
struct Episode {
    /// The runtime.
    let runtime: ProcessRuntime
    /// Its run.
    let running: Task<Void, Never>
}

/// What one episode switch showed.
struct EpisodeReading: Equatable {
    /// The process's accounts followed the episode.
    let running: Bool
    /// Agent access logged the episode's change at a time of the episode's own clock estimate.
    let inItsHour: Bool
}

extension CompositionWorld {
    /// A new episode over the same root: a fresh runtime the process's accounts switch to, running, after its own first
    /// parked `/sync` (counted from the one after every request its predecessors made) is answered with `firstSync`.
    func nextEpisode(firstSync: JSONValue = ["next_batch": "s2"]) async throws -> Episode {
        let next = try ProcessRuntime(environment: host.environment.runtime, agentStatus: host.environment.agentStatus, logouts: host.environment.logouts)
        await access.switchTo(ProcessAccess.Episode(runtime: next))
        let first = syncs.nextOrdinal()
        let running = manual.activity.root("test.runtime") { await next.run() }
        try await syncs.answerFirstParked(from: first, with: firstSync)
        try await settle()
        return Episode(runtime: next, running: running)
    }
}

extension CompositionWorld {
    /// A connection of the test client whose request was recorded and then approved through `approveAgentClient` at
    /// `scope`, every verified account granted.
    func approvedConnection(on serving: AccessServing, scope: JSONValue) async throws -> ApprovedConnection {
        let connection = serving.listener.open(clientNamed: CompositionWorld.client)
        _ = await connection.initialize()
        _ = await connection.call(2, "get_operation", #"{"operation":"op-unknown"}"#)
        try await settle()
        let approved = await send("approveAgentClient", ["client": .string(CompositionWorld.client), "scope": scope])
        try #require(approved[member: "ok"] == true)
        let bytes = try #require(Self.hexBytes(approved[member: "result"][member: "client"]))
        try await settle()
        return ApprovedConnection(client: connection, key: try ClientKey(bytes: bytes))
    }

    /// The bytes of a hex string value, `nil` for anything else.
    static func hexBytes(_ value: JSONValue) -> [UInt8]? {
        guard case .string(let hex) = value else {
            return nil
        }
        return GrantHex.bytes(of: hex)
    }

    /// The account's homeserver clock now, `nil` while unknown.
    func knownNow(on account: AccountKey) -> ServerInstant? {
        guard case .known(let now) = host.environment.runtime.serverClocks.now(on: account) else {
            return nil
        }
        return now
    }

    /// A `/sync` joining `!room` (created by Bob, Alice joined) with no message yet.
    static func joinedRoom(next: String) -> JSONValue {
        [
            "next_batch": .string(next),
            "rooms": [
                "join": [
                    "!room:fabric.test": [
                        "state": [
                            "events": [
                                [
                                    "type": "m.room.create", "state_key": "", "sender": "@bob:fabric.test", "event_id": "$create-room",
                                    "origin_server_ts": 1_793_005_200_000, "content": ["creator": "@bob:fabric.test", "room_version": "10"],
                                ],
                                [
                                    "type": "m.room.member", "state_key": "@alice:fabric.test", "sender": "@alice:fabric.test", "event_id": "$alice-room",
                                    "origin_server_ts": 1_793_005_200_000, "content": ["membership": "join"],
                                ],
                            ]
                        ],
                        "timeline": ["events": [], "limited": false],
                    ]
                ]
            ],
        ]
    }

    /// A `/sync` with one message of Bob's in `!room`.
    static func message(_ id: String, next: String) -> JSONValue {
        [
            "next_batch": .string(next),
            "rooms": [
                "join": [
                    "!room:fabric.test": [
                        "timeline": [
                            "events": [
                                [
                                    "type": "m.room.message", "sender": "@bob:fabric.test", "event_id": .string(id), "origin_server_ts": 1_793_005_260_000,
                                    "content": ["msgtype": "m.text", "body": "hello"],
                                ]
                            ],
                            "limited": false,
                        ]
                    ]
                ]
            ],
        ]
    }
}

/// A connection of an approved client and the client's key.
struct ApprovedConnection {
    /// The connection.
    let client: InProcessClient
    /// The client's key.
    let key: ClientKey
}

/// Agent access serving in a `CompositionWorld`.
struct AccessServing {
    /// Where the test opens connections.
    let listener: TrackedAccessListener
    /// The composed service.
    let service: AgentAccessService
    /// Its run.
    let task: Task<Void, Never>
}
