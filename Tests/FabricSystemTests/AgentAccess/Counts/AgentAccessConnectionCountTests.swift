import FabricCore
@testable import FabricHostKit
import FabricStore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// Exercise idle connections and verify that they do not acquire an account lease or add network traffic.
@Suite(.scratchDirectory, .serialized)
struct AgentAccessConnectionCountTests {
    /// AA-B2 `connectedClientsAddNoWakeupAndOwnNoAccount`, first leg, in the test process (`HostRig`, so the clocks'
    /// sleepers read by label): with the agent owning alice's account, two simulated hours with four approved clients
    /// connected through the shipped relay and idle leave the agent the sleepers and the requests of two hours with
    /// none connected.
    @Test func connectedClientsAddNoWakeupOrRequest() async throws {
        try await HostRig.with(named: "connected-idle") { rig in
            let idle = try await ConnectedIdleRun.start(rig)
            let alone = try await idle.stretch()

            let clients = try await idle.connectApproved()
            let connected = try await idle.stretch()
            for client in clients {
                try await client.disconnect()
                await client.stop()
            }

            #expect(connected.sleepers == alone.sleepers)
            #expect(connected.requests == alone.requests)
        }
    }

    /// After the demand expires, the background process must give up the account lease.
    @Test func connectedClientsOwnNoAccountWithDeliveryOff() async throws {
        try await MCPScenario.with(owner: .app) { kit in
            let identities = try await kit.approvedIdentities(4)
            try await kit.writeBackgroundDelivery(.off)
            try await kit.restartAgentAlone()
            var clients: [MCPClientPeer] = []
            for identity in identities {
                clients.append(try await kit.connect(as: identity))
            }
            _ = try await clients[0].callTool("list_accounts", arguments: [:])
            try await kit.settle()
            try await kit.quitApp()
            _ = try await kit.agent.waitForOwning(kit.world.alice.key)
            try await kit.settle()
            let firstCalled = try await kit.servingPlan()
            try await kit.rig.advance(by: .seconds(300))
            _ = try await kit.idleStretch()
            let ownsNone = try await kit.leaseCount()
            _ = try await clients[1].callTool("list_accounts", arguments: [:])
            try await kit.settle()
            let whileCalled = try await kit.servingPlan()
            let whileOwning = try await kit.leaseCount()
            try await kit.rig.advance(by: .seconds(300))
            try await kit.settle()

            let stretch = try await kit.idleStretch()
            let afterwards = try await kit.servingPlan()
            let released = try await kit.leaseCount()
            for client in clients {
                try await client.disconnect()
                await client.stop()
            }

            #expect(firstCalled == "own")
            #expect(whileCalled == "own")
            #expect(afterwards != "own")
            #expect(stretch.requests == [:])
            #expect(ownsNone == 0)
            #expect(whileOwning == 1)
            #expect(released == ownsNone)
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

extension MCPScenario {
    func leaseCount() async throws -> Int {
        try await agent.command("leases", [:]).member("leases").elements().count
    }

    /// The plan the agent's `ServingStanding` reported last (`servingPlan`'s `plan`: `own`, `idle`, `stop` or `none`).
    func servingPlan() async throws -> String {
        try await agent.command("probe", ["probe": "servingPlan"]).decode(String.self, at: "plan")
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
    /// two hours, its live task count and its serving plan, so both stretches compare at the same phase of every schedule.
    func stretch() async throws -> IdleAgentReading {
        try await rig.time.advance(by: IdleAgentRun.idle)
        let mark = requests.sent(by: agent.name).count
        try await rig.time.advance(by: IdleAgentRun.idle)
        let plan = try await agent.command("probe", ["probe": "servingPlan"]).decode(String.self, at: "plan")
        return IdleAgentReading(
            sleepers: MemberResidue.sleepers(of: agent.time).sorted(), requests: IdleSchedule.tally(requests.sent(by: agent.name).dropFirst(mark)),
            liveTasks: MemberResidue.liveTasks(of: agent), rows: [:], plan: plan)
    }
}
