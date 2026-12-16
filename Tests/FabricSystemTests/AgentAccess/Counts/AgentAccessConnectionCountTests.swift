import FabricCore
@testable import FabricHostKit
import FabricStore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// AA-B2 and AA-B11 (agent access 14) as counted tests over the production composition in an agent-role host on the
/// manual clocks (`MCPScenario`, the official SDK through the shipped relay): what connected clients cost the agent is
/// read as exact counts (the host's `census`, its clock's sleepers, the requests at its listener and agent access's
/// `accessWork`), never as CPU, latency or footprint, which `AgentAccessReportTests` reports.
@Suite(.scratchDirectory, .serialized)
struct AgentAccessConnectionCountTests {
    /// AA-B11 `connectionsHoldAFixedCensusEach`: connecting two clients (connect, discover and `tools/list`) and then two
    /// more adds the same census entries both times; each connection reads the catalog once (its listing) and the grant
    /// set twice (the connection bounds' admission and the listing's standing), with no statement on any account store;
    /// once all four disconnect, the census is the idle census again.
    ///
    /// The agent owns alice's account, so its own sync reads her store too, and a settle cannot see a long-poll answer
    /// tuwunel has not sent yet: a late answer read inside a window would count as the connections' statements. So the
    /// agent's sync is held at its listener first (`holdAgentSync()`), and each window holds news for alice that bob
    /// wrote at the server, which the agent would read at the window's settle if its sync were not held. The store
    /// statements are then the connections' alone on every run, however late tuwunel answers.
    @Test func connectionsHoldAFixedCensusEach() async throws {
        try await MCPScenario.with(owner: .agent, catalog: .production) { kit in
            // Arrange
            let held = try await kit.holdAgentSync()
            let idle = try await kit.census()
            _ = try await kit.accessWork()

            // Act
            var clients: [MCPClientPeer] = []
            try await kit.bobSendsNews("census-news-0")
            for number in 0..<2 {
                clients.append(try await kit.listedConnection(as: "census-\(number)"))
            }
            try await kit.settle()
            let two = try await kit.census()
            let firstWork = try await kit.accessWork()
            try await kit.bobSendsNews("census-news-1")
            for number in 2..<4 {
                clients.append(try await kit.listedConnection(as: "census-\(number)"))
            }
            try await kit.settle()
            let four = try await kit.census()
            let secondWork = try await kit.accessWork()
            for client in clients {
                try await client.disconnect()
                await client.stop()
            }
            try await kit.settle()
            let closed = try await kit.census()
            let syncs = try await kit.agent.listener.log(since: held).filter { $0.path == SystemSync.path }

            // Assert
            let firstTwo = IdleAgentReading.changes(from: idle, to: two)
            #expect(!firstTwo.isEmpty)
            #expect(IdleAgentReading.changes(from: two, to: four) == firstTwo)
            #expect(secondWork == firstWork)
            #expect(firstWork == AccessWorkReading(catalogReads: 2, grantSetReads: 4, storeStatements: 0))
            #expect(IdleAgentReading.changes(from: idle, to: closed) == [:])
            #expect(syncs.filter { $0.progress == .inFlight }.map(\.faults) == [["delay"]])
            #expect(syncs.last?.progress == .inFlight)
        }
    }

    /// AA-B2 `connectedClientsAddNoWakeupAndOwnNoAccount`, first leg, in the test process (`HostRig`, so the clocks'
    /// sleepers read by label): with the agent owning alice's account, two simulated hours with four approved clients
    /// connected through the shipped relay and idle leave the agent the sleepers and the requests of two hours with
    /// none connected.
    @Test func connectedClientsAddNoWakeupOrRequest() async throws {
        try await HostRig.with(named: "connected-idle") { rig in
            // Arrange
            let idle = try await ConnectedIdleRun.start(rig)
            let alone = try await idle.stretch()

            // Act
            let clients = try await idle.connectApproved()
            let connected = try await idle.stretch()
            for client in clients {
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            #expect(connected.sleepers == alone.sleepers)
            #expect(connected.requests == alone.requests)
        }
    }

    /// AA-B2's second leg: with background delivery off and the app quit, the agent serves on demand. A call of one of
    /// four connected approved clients demands alice's account, so the agent owns it, which shows the clients are
    /// approved and demand reaches the agent; once the call's window and the linger after it have passed, two simulated
    /// hours with the four clients still connected and idle make the agent own no account and send no request.
    ///
    /// The census reads the same (AA 14). A first demand, released and idle for two simulated hours, leaves the census
    /// of an agent that owns no account (no lease tracked) with the four clients connected, once the statement caches
    /// the first call warms hold their texts. The second demand's ownership shows in it as one lease tracked, and once
    /// that demand is released and two more hours have passed the census is the no-account census again: an ownership
    /// leaves nothing of the account in the agent, not even a residue that sends no request.
    ///
    /// The first call is made while the app still owns the account, and the app quits after it, so the call's demand
    /// then makes the agent own the account. Until the owner's runtime is in place, the agent reads an account through
    /// its own reader pool, which keeps every statement it prepares: a call that starts an ownership reads its cursor's
    /// keys there, and so does the listing its client makes after the call (the account's facts), unless the start got
    /// further first. A first call made while the app owns the account reads everything there, so the pool's texts are
    /// final before the census is read, and the second call's start cannot add one, however its reads and the start
    /// interleave.
    ///
    /// The agent's first ownership then waits for the app's `app.lock`, a wait outside the rig that a settle cannot see
    /// end, so the test waits for the agent's `owning` transition before any clock moves. No clock moved since the call,
    /// so its window is still open and the agent owns the account; otherwise a late handover could let the window and
    /// the linger pass first, and the agent's first ownership, with its one-time statements, would be the second call's.
    @Test func connectedClientsOwnNoAccountWithDeliveryOff() async throws {
        try await MCPScenario.with(owner: .app, catalog: .withFixtures) { kit in
            // Arrange
            let identities = try await kit.approvedIdentities(4)
            try await kit.writeBackgroundDelivery(.off)
            try await kit.restartAgentAlone()
            var clients: [MCPClientPeer] = []
            for identity in identities {
                clients.append(try await kit.connect(as: identity))
            }
            _ = try await clients[0].callTool("fixture_numbers", arguments: ["from": 0, "count": 1])
            try await kit.settle()
            try await kit.quitApp()
            _ = try await kit.agent.waitForOwning(kit.world.alice.key)
            try await kit.settle()
            let firstCalled = try await kit.servingPlan()
            try await kit.rig.advance(by: .seconds(300))
            _ = try await kit.idleStretch()
            let ownsNone = try await kit.residueCensus()
            _ = try await clients[1].callTool("fixture_numbers", arguments: ["from": 0, "count": 1])
            try await kit.settle()
            let whileCalled = try await kit.servingPlan()
            let whileOwning = try await kit.residueCensus()
            try await kit.rig.advance(by: .seconds(300))
            try await kit.settle()

            // Act
            let stretch = try await kit.idleStretch()
            let afterwards = try await kit.servingPlan()
            let released = try await kit.residueCensus()
            for client in clients {
                try await client.disconnect()
                await client.stop()
            }

            // Assert
            #expect(firstCalled == "own")
            #expect(whileCalled == "own")
            #expect(afterwards != "own")
            #expect(stretch.requests == [:])
            #expect(ownsNone["live(leases.tracked)", default: 0] == 0)
            #expect(IdleAgentReading.changes(from: ownsNone, to: whileOwning)["live(leases.tracked)"] == 1)
            #expect(IdleAgentReading.changes(from: ownsNone, to: released) == [:])
        }
    }
}

/// What the agent host did over one idle stretch of `IdleAgentRun.idle` (`MCPScenario.idleStretch()`).
struct IdleStretch: Sendable, Equatable {
    /// How many tasks sleep on the agent's clocks at the end.
    let sleepers: Int
    /// The agent's requests over the stretch (`METHOD path`) with how often each was made.
    let requests: [String: Int]
}

/// What agent access read since the probe's last read (`accessWork`, agent access 17.3).
struct AccessWorkReading: Sendable, Equatable {
    /// Reads of the catalog.
    let catalogReads: Int
    /// Reads of the grant set.
    let grantSetReads: Int
    /// Statements run on every account store together.
    let storeStatements: Int
}

extension MCPScenario {
    /// The agent host's resource census by measure (`census`).
    func census() async throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for member in try await agent.command("census", [:]).member("counts").members() {
            counts[member.key.rawValue] = try member.value.decode(Int.self)
        }
        return counts
    }

    /// The census as a residue check compares it (`MemberResidue.census(of:)`'s reading over the `census` line): the
    /// statements outside every cache in place of the open and the cached statements, since which reader of a pool first
    /// prepares a text depends on how one instant's reads interleave (CR-W13-133).
    func residueCensus() async throws -> [String: Int] {
        var counts = try await census()
        let statements = counts.removeValue(forKey: "live(sqlite.statements)") ?? 0
        let cached = counts.removeValue(forKey: "live(sqlite.statements.cached)") ?? 0
        counts["live(sqlite.statements) uncached"] = statements - cached
        return counts
    }

    /// What agent access read since the last call (`accessWork`).
    func accessWork() async throws -> AccessWorkReading {
        let work = try await agent.command("probe", ["probe": "accessWork"])
        let statements = try work.member("stores").elements().map { try $0.decode(Int.self, at: "statements") }.reduce(0, +)
        return AccessWorkReading(
            catalogReads: try work.decode(Int.self, at: "catalogReads"), grantSetReads: try work.decode(Int.self, at: "grantSetReads"),
            storeStatements: statements)
    }

    /// The plan the agent's `ServingStanding` reported last (`servingPlan`'s `plan`: `own`, `idle`, `stop` or `none`).
    func servingPlan() async throws -> String {
        try await agent.command("probe", ["probe": "servingPlan"]).decode(String.self, at: "plan")
    }

    /// Holds the agent's `/sync` away from tuwunel until the rig's clocks move an hour, and returns the mark of its
    /// listener's log from before the hold. Every long poll the agent asks from now on waits an hour of the listener's
    /// clock before the listener forwards it, and the rig advances 30 s, so the poll the agent had out ends at its
    /// virtual timeout and its next one waits at the listener. Until a clock moves again the agent has no request at
    /// tuwunel, so nothing tuwunel writes or answers late reaches it.
    func holdAgentSync() async throws -> Int {
        let mark = try await agent.listener.logMark()
        _ = try await agent.listener.addRule(SystemSync.longPoll, .delay(.seconds(3_600), at: .request))
        try await rig.advance(by: .seconds(30))
        try await settle()
        return mark
    }

    /// Bob sends `transaction` as a text message to the plain room straight at tuwunel: news for alice's sync, which
    /// the next settle hands to a long poll of hers parked at tuwunel.
    func bobSendsNews(_ transaction: String) async throws {
        _ = try await rig.tenant.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(world.plainRoom.rawValue)/send/m.room.message/\(transaction)",
                body: ["msgtype": "m.text", "body": .string(transaction)]),
            as: world.bob
        ).requiring(status: 200..<300, path: "send")
    }

    /// A client of `identity` connected (connect and discover) that read `tools/list` once, approved or not.
    func listedConnection(as identity: String) async throws -> MCPClientPeer {
        let client = try await connect(as: identity)
        _ = try await client.listTools()
        return client
    }

    /// `count` clients approved Read Only on alice's account through the app's writer, each disconnected again; their
    /// identities, for `connect(as:)`.
    func approvedIdentities(_ count: Int) async throws -> [String] {
        var identities: [String] = []
        for _ in 0..<count {
            let client = try await self.client(.read)
            identities.append(lastApprovedIdentity)
            try await client.disconnect()
            await client.stop()
        }
        try await settle()
        return identities
    }

    /// Advances the rig by `IdleAgentRun.idle` and reads what the agent host did meanwhile: the requests at its
    /// listener and how many tasks sleep on its clocks at the end.
    func idleStretch() async throws -> IdleStretch {
        try await settle()
        let mark = try await agent.listener.logMark()
        try await rig.advance(by: IdleAgentRun.idle)
        try await settle()
        let requests = try await agent.listener.finishedLog(since: mark).map { "\($0.method) \($0.path)" }
        let sleepers = try await agent.command("clock", [:]).decode(Int.self, at: "sleepers")
        return IdleStretch(sleepers: sleepers, requests: IdleSchedule.tally(requests))
    }
}

/// AA-B2's first leg in a `HostRig`: an agent member serving agent access that owns alice's account, four clients that
/// an app member approved Read Only, and idle stretches read by the sleepers' labels and the requests sent.
struct ConnectedIdleRun: Sendable {
    /// The rig.
    let rig: HostRig
    /// The agent member.
    let agent: RigHost
    /// The agent's requests.
    let requests: MemberRequests
    /// The agent's access port.
    let port: UInt16
    /// The approved clients' identities.
    let identities: [String]

    /// Turns agent access on as Settings writes it, launches the agent, signs alice in through it, has four clients make
    /// their first call (refused, which records each request) and an app member approve them through the app's writer,
    /// and returns once the agent owns the account again.
    static func start(_ rig: HostRig) async throws -> ConnectedIdleRun {
        IdleServer.answer(rig.server)
        let preferences = try await DevicePreferences.open(FabricPaths(root: rig.root), profile: .host, signals: LocalOnlySignals())
        try await preferences.setAgentAccess(.on)
        let requests = MemberRequests()
        let agent = try await rig.launch(.agent, IdleAccess.on.arguments, through: { requests.transport(over: $0) })
        let account = try await rig.signIn("alice", through: agent)
        let owned = try await agent.waitForOwning(account.key)
        let listening = try await agent.next(event: "accessListening") { _ in true }
        guard let port = UInt16(exactly: try listening.data.decode(Int64.self, at: "port")) else {
            throw AccessServerStartFailure.failed("accessListening named no TCP port")
        }
        let identities = (0..<4).map { "claude-idle-\($0)" }
        for identity in identities {
            let client = try await Self.connect(identity, port: port)
            let refused = ToolCallAnswer(try await client.callTool("get_operation", arguments: ["operation": "op_AAAAAAAAAAAAAAAAAAAAAA"]))
            try await client.disconnect()
            await client.stop()
            try #require(
                refused == ToolCallAnswer(isError: true, leadingCode: "client_not_approved"),
                "Request from \(identity): \(refused.leadingCode)")
        }
        try await rig.time.settle()
        let app = try await rig.launch(.app)
        let handedOver = try await app.waitForOwning(account.key, after: owned)
        for identity in identities {
            _ = try await app.command("approveAgentClient", ["client": .string(identity), "scope": "read"])
        }
        try await rig.time.settle()
        _ = try await app.quit()
        _ = try await agent.waitForOwning(account.key, after: handedOver)
        try await rig.time.settle()
        return ConnectedIdleRun(rig: rig, agent: agent, requests: requests, port: port, identities: identities)
    }

    /// A client of `identity` connected to the agent through the shipped relay.
    private static func connect(_ identity: String, port: UInt16) async throws -> MCPClientPeer {
        let client = try await MCPClientPeer.start()
        try await client.connect(.relay(host: try HostBinary.built.url(), port: port, identity: identity), era: .modern)
        return client
    }

    /// The four approved clients, connected and idle.
    func connectApproved() async throws -> [MCPClientPeer] {
        var clients: [MCPClientPeer] = []
        for identity in identities {
            clients.append(try await Self.connect(identity, port: port))
        }
        try await rig.time.settle()
        return clients
    }

    /// Two simulated hours, then two more read: the agent's sleepers by label at the end, its requests of the second
    /// two hours, its census and its serving plan, so both stretches compare at the same phase of every schedule.
    func stretch() async throws -> IdleAgentReading {
        try await rig.time.advance(by: IdleAgentRun.idle)
        let mark = requests.sent(by: agent.name).count
        try await rig.time.advance(by: IdleAgentRun.idle)
        let plan = try await agent.command("probe", ["probe": "servingPlan"]).decode(String.self, at: "plan")
        return IdleAgentReading(
            sleepers: MemberResidue.sleepers(of: agent.time).sorted(), requests: IdleSchedule.tally(requests.sent(by: agent.name).dropFirst(mark)),
            census: MemberResidue.census(of: agent), rows: [:], plan: plan)
    }
}
