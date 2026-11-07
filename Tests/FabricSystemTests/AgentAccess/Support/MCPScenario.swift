import FabricCore
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import Foundation
import Synchronization

/// A system scenario with agent access (agent access 17.3): tuwunel behind the rig's listeners, an app host that writes
/// every grant and answer through the app's own writers (only the app writes grants), an agent host serving the
/// production composition (`--agent-access on`, or `fixtures` for the fixture catalog) on a port the system
/// picks, the standard world, and approved MCP clients driving the shipped relay through the official SDK. The rig
/// settles while the agent host listens, so a scenario waits for what a call set in motion with `settle()`.
///
/// ```swift
/// try await MCPScenario.with(owner: .app, catalog: .withFixtures) { kit in
///     let client = try await kit.client(.readAndSend)
///     let answer = try await client.callTool("fixture_step", arguments: [...])
/// }
/// ```
final class MCPScenario: Sendable {
    /// The rig the hosts run on.
    let rig: ProcessRig
    /// Who owns alice's account while the scenario runs.
    let owner: MCPOwner
    /// The catalog the agent host serves.
    let catalog: ServedCatalog
    /// The world the scenario starts with.
    let world: StandardWorld
    /// The agent host that serves the clients now and its access port.
    private let serving: Mutex<AgentServing>
    /// The app host while it runs: always under `.app`, only while it answers under `.agent`.
    private let app: Mutex<ProcessRigHost?>
    /// How many clients the scenario approved, which numbers their identities.
    private let approved = Mutex(0)
    /// How many of the world's scratch rooms cases took.
    private let scratchTaken = Mutex(0)

    /// A scenario's parts.
    private init(
        rig: ProcessRig, owner: MCPOwner, catalog: ServedCatalog, world: StandardWorld, agent: ProcessRigHost, port: UInt16, app: ProcessRigHost?
    ) {
        self.rig = rig
        self.owner = owner
        self.catalog = catalog
        self.world = world
        serving = Mutex(AgentServing(host: agent, port: port))
        self.app = Mutex(app)
    }

    /// Runs `body` on a fresh scenario: agent access turned on as Settings writes it, the agent host serving `catalog`,
    /// alice signed in and the rest of the standard world built at the server, and under `.app` an app host running
    /// that owns alice's account; the rig is settled before `body` runs.
    ///
    /// The world is built at the server before the owning host's first sync reads it: under `.app` the app host
    /// launches after it, and under `.agent` the agent host that signed alice in quits and another starts, so no room of
    /// the world is still on its way to the owner when `body` runs (a settle cannot see news tuwunel has not answered a
    /// long poll with yet).
    ///
    /// By default alice signs in through the agent host first, so the agent has read the homeserver's clock (a `Date`)
    /// while it owned the account: an agent process that never owned an account has no estimate of that server's
    /// clock, and agent access then refuses every command's daily quota as `rate_limited` (12.1, reported by W12.7f).
    /// `.throughApp` signs alice in through the app host before the agent starts, so the agent never owns her account,
    /// for the tests of what the agent does for accounts it does not own; the owner is then the app.
    static func with<Result: Sendable>(
        owner: MCPOwner = .app, catalog: ServedCatalog = .production, signIn: AliceSignIn = .throughAgent, test: String = #function,
        file: String = #fileID, isolation: isolated (any Actor)? = #isolation, _ body: (MCPScenario) async throws -> Result
    ) async throws -> Result {
        try await ProcessRig.with(test: test, file: file) { rig in
            let preferences = try await DevicePreferences.open(FabricPaths(root: rig.root), profile: .host, signals: SilentSignals())
            try await preferences.setAgentAccess(.on)
            let agent: ProcessRigHost
            let world: StandardWorld
            let running: ProcessRigHost?
            switch (signIn, owner) {
            case (.throughAgent, .app):
                agent = try await rig.launch(.agent, arguments: catalog.arguments)
                world = try await StandardWorld.build(on: rig, through: agent)
                try await rig.settle()
                running = try await rig.launch(.app)
            case (.throughAgent, .agent):
                let signingIn = try await rig.launch(.agent, arguments: catalog.arguments)
                world = try await StandardWorld.build(on: rig, through: signingIn)
                try await rig.settle()
                try await signingIn.quit()
                agent = try await rig.launch(.agent, arguments: catalog.arguments)
                running = nil
            case (.throughApp, _):
                let app = try await rig.launch(.app)
                world = try await StandardWorld.build(on: rig, through: app)
                try await rig.settle()
                agent = try await rig.launch(.agent, arguments: catalog.arguments)
                running = app
            }
            let port = try await AccessServerStart.of(agent).port
            try await rig.settle()
            let ownedBy: MCPOwner = running == nil ? .agent : .app
            return try await body(MCPScenario(rig: rig, owner: ownedBy, catalog: catalog, world: world, agent: agent, port: port, app: running))
        }
    }

    /// A new client approved at `scope` on alice's account through the app's writer (agent access 4.4, 4.5): its first
    /// call records its request and is refused, the rig settles so the request row is written, the app host's `approveAgentClient` line approves it as the approval
    /// sheet does, the agent reads the new grant on the change of access the app posts, and the client connects again.
    /// Each client gets its own identity.
    func client(_ scope: GrantScope, era: MCPClientEra = .modern) async throws -> MCPClientPeer {
        let identity = approved.withLock { count in
            count += 1
            return Self.identity(number: count)
        }
        let requester = try await connect(as: identity, era: era)
        let refused = ToolCallAnswer(try await requester.callTool("get_operation", arguments: ["operation": "op_AAAAAAAAAAAAAAAAAAAAAA"]))
        try await requester.disconnect()
        await requester.stop()
        guard refused == ToolCallAnswer(isError: true, leadingCode: "client_not_approved") else {
            throw MCPScenarioFailure.firstCallNotRefused(refused.leadingCode)
        }
        try await rig.settle()
        try await withApp { app in
            _ = try await app.command("approveAgentClient", ["client": .string(identity), "scope": .string(scope.rawValue)])
        }
        try await rig.settle()
        return try await connect(as: identity, era: era)
    }

    /// The identity of the client `client(_:era:)` approved last, for a second connection of the same client.
    var lastApprovedIdentity: String {
        Self.identity(number: approved.withLock { $0 })
    }

    /// The identity of the `number`th approved client.
    private static func identity(number: Int) -> String {
        number == 1 ? "claude-test" : "claude-test-\(number)"
    }

    /// A client of `identity` connected through the shipped relay, approved or not.
    func connect(as identity: String, era: MCPClientEra = .modern) async throws -> MCPClientPeer {
        let client = try await MCPClientPeer.start()
        let port = serving.withLock { $0.port }
        try await client.connect(.relay(host: try HostBinary.built.url(), port: port, identity: identity), era: era)
        return client
    }

    /// A scratch room of the world no earlier call took (agent access 17.3's pool): alice created it, so she holds
    /// every power, and bob has joined it, so a case that writes disturbs no other case.
    func scratchRoom() throws -> RoomId {
        let index = scratchTaken.withLock { taken in
            defer { taken += 1 }
            return taken
        }
        guard index < world.scratchRooms.count else {
            throw MCPScenarioFailure.scratchRoomsTaken(world.scratchRooms.count)
        }
        return world.scratchRooms[index]
    }

    /// The membership of `user` in `room` as alice reads the room's state at the server, `nil` when the room has no
    /// member event of the user.
    func membership(of user: UserId, in room: RoomId) async throws -> String? {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state"), as: world.alice.user
        ).requiring(status: 200..<300, path: "state")
        let member = try response.document().root.elements().first { event in
            (try? event.decode(String.self, at: "type")) == "m.room.member" && (try? event.decode(String.self, at: "state_key")) == user.rawValue
        }
        return try member?.member("content").decode(String.self, at: "membership")
    }

    /// The agent host that serves the clients now.
    var agent: ProcessRigHost {
        serving.withLock { $0.host }
    }

    /// Quits the app host (when it runs) and then the agent host, and launches another agent host on the same root,
    /// which serves on a new port, owns alice's account and remembers nothing the first held in memory; settles once it
    /// listens. Clients connected before are cut off; connect again. The app quits first because an agent host that
    /// only observes an account another process owns does not exit on `quit` (reported by W12.7f); a quit, not a kill,
    /// since crash safety is checked by in-process fault injection (docs/TESTING.md rule 5).
    func restartAgentAlone() async throws {
        if let running = app.withLock({ $0 }) {
            try await running.quit()
            app.withLock { $0 = nil }
            try await rig.settle()
        }
        try await agent.quit()
        let restarted = try await rig.launch(.agent, arguments: catalog.arguments)
        let port = try await AccessServerStart.of(restarted).port
        serving.withLock { $0 = AgentServing(host: restarted, port: port) }
        try await rig.settle()
    }

    /// The steps the agent posted `fab1.a.step` notices for, oldest first, as the step sheet's notice opens them: each
    /// step's id in hex.
    func postedSteps() throws -> [String] {
        try SharedNotificationCenter(file: rig.center).state().adds.compactMap { notification in
            guard case .agentAccess(.step(let step, _)) = notification.request.activation.destination else {
                return nil
            }
            return step.bytes.map { byte in String(byte >> 4, radix: 16) + String(byte & 0x0f, radix: 16) }.joined()
        }
    }

    /// Answers the step `step` on alice's account as the step sheet's Allow (`allow`) or Don't Allow does, through the
    /// app host's `answerAgentStep` line (the app's writer), and settles.
    func answerStep(_ step: String, allow: Bool) async throws {
        try await withApp { app in
            try await Self.answer(step, allow: allow, on: world.alice.key, through: app)
        }
        try await rig.settle()
    }

    /// Answers `step` as `answerStep(_:allow:)` does, under `.app`, and returns once the app host consumed the news the
    /// allowed command made at the server (a member or state event the kind's status waits to see): the app's long poll
    /// parked before the answer is the one that news answers, since nothing else changes at the server meanwhile, so the
    /// wait ends on that answer and never on time.
    func answerStepAndReadItsNews(_ step: String) async throws {
        guard let running = app.withLock({ $0 }) else {
            throw MCPScenarioFailure.noRunningApp
        }
        try await rig.settle()
        let poll = try await running.parkedPoll()
        try await Self.answer(step, allow: true, on: world.alice.key, through: running)
        try await rig.settle()
        try await running.waitForAnswer(to: poll)
        try await rig.settle()
    }

    /// Records the answer to `step` through the running app host and returns before anything acts on it, so a test can
    /// stop the app (`rig.stop`) before the agent's submission is imported. Only under `.app`.
    func recordStepAnswer(_ step: String, allow: Bool) async throws -> ProcessRigHost {
        guard let running = app.withLock({ $0 }) else {
            throw MCPScenarioFailure.noRunningApp
        }
        try await Self.answer(step, allow: allow, on: world.alice.key, through: running)
        return running
    }

    /// The `answerAgentStep` line.
    private static func answer(_ step: String, allow: Bool, on account: AccountKey, through app: ProcessRigHost) async throws {
        _ = try await app.command("answerAgentStep", ["step": .string(step), "account": .string(account.rawValue), "allow": .bool(allow)])
    }

    /// Writes this Mac's background-delivery preference into the rig's `registry.sqlite` as the app's Settings pane does.
    func writeBackgroundDelivery(_ preference: BackgroundDeliveryPreference) async throws {
        let preferences = try await DevicePreferences.open(FabricPaths(root: rig.root), profile: .host, signals: SilentSignals())
        try await preferences.setBackgroundDelivery(preference)
    }

    /// The users joined to `room` as bob reads it at the server (`GET /joined_members`), sorted.
    func joinedMembers(of room: RoomId) async throws -> [String] {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/joined_members"), as: world.bob
        ).requiring(status: 200..<300, path: "joined_members")
        return try response.document().root.member("joined").members().map(\.key.rawValue).sorted()
    }

    /// The agent-origin operations alice's store holds, by their tools, as the agent host's `agentOperations` probe
    /// reads them.
    func agentOperationTools() async throws -> [String] {
        let answer = try await agent.command("probe", ["probe": "agentOperations", "account": .string(world.alice.key.rawValue)])
        return try answer.member("operations").elements().map { try $0.decode(String.self, at: "tool") }
    }

    /// Settles the rig: every host and listener reached its next wait.
    func settle() async throws {
        try await rig.settle()
    }

    /// Runs `body` with the app host: the running one under `.app`; under `.agent` one launched for it and quit after,
    /// so the agent owns the account again.
    private func withApp(_ body: (ProcessRigHost) async throws -> Void) async throws {
        if let running = app.withLock({ $0 }) {
            try await body(running)
            return
        }
        let launched = try await rig.launch(.app)
        try await body(launched)
        try await launched.quit()
    }
}

/// The agent host serving a scenario's clients and the port it listens on.
private struct AgentServing: Sendable {
    /// The host.
    let host: ProcessRigHost
    /// Its access port.
    let port: UInt16
}

/// Who owns alice's account while a scenario runs (agent access 2.4, 17.3).
enum MCPOwner: Sendable, CaseIterable {
    /// The app runs and owns it.
    case app
    /// The app signed in and quit; the agent owns it.
    case agent
}

/// Which host alice signs in through when a scenario starts.
enum AliceSignIn: Sendable {
    /// The agent host, which then owns the account until an app host takes it over.
    case throughAgent
    /// The app host, before the agent starts, so the agent never owns the account.
    case throughApp
}

/// The scope a client is approved at (agent access 4.2), as `approveAgentClient` names it.
enum GrantScope: String, Sendable {
    /// Read Only.
    case read
    /// Read and Send.
    case readAndSend
}

/// The catalog the agent host serves (agent access 7, 17.3): production's (`--agent-access on`) or production's followed
/// by the fixtures' (`--agent-access fixtures`).
enum ServedCatalog: Sendable {
    /// The catalog that ships.
    case production
    /// Production's tools, then `FabricAgentAccessFixtures`'.
    case withFixtures

    /// The agent host's options.
    var arguments: [String] {
        let access =
            switch self {
            case .production: "on"
            case .withFixtures: "fixtures"
            }
        return ["--agent-access", access, "--access-port", "any", "--presenter-authorization", "authorized"]
    }
}

/// The world a scenario starts with (agent access 17.3): alice signed in through a host, and, built at the server as the
/// counterpart's side, bob and carol (tenant users), a plain room bob created and both joined, and a pool of scratch
/// rooms alice created and bob joined, for cases that write. It records every identifier it made, so oracles compare.
struct StandardWorld: Sendable {
    /// Alice's account, signed in on the rig's root.
    let alice: SystemAccount
    /// Bob, who shares the plain room and the scratch rooms with alice.
    let bob: TestAccount
    /// Carol, who shares no room with alice.
    let carol: TestAccount
    /// The plain (unencrypted) room bob created and alice joined, where alice holds no power.
    let plainRoom: RoomId
    /// Rooms alice created and bob joined, each handed to one case (`MCPScenario.scratchRoom()`).
    let scratchRooms: [RoomId]

    /// How many scratch rooms a world holds.
    static let scratchRoomCount = 2

    /// Signs alice in through `host` and builds the rest at the server.
    static func build(on rig: ProcessRig, through host: ProcessRigHost) async throws -> StandardWorld {
        let alice = try await rig.signIn("alice", through: host)
        let bob = try await rig.tenant.registerUser(prefix: "bob")
        let carol = try await rig.tenant.registerUser(prefix: "carol")
        let plainRoom = try await rig.room(createdBy: bob, joining: [alice.user])
        var scratchRooms: [RoomId] = []
        for _ in 0..<scratchRoomCount {
            scratchRooms.append(try await rig.room(createdBy: alice.user, joining: [bob]))
        }
        return StandardWorld(alice: alice, bob: bob, carol: carol, plainRoom: plainRoom, scratchRooms: scratchRooms)
    }
}

/// A tool call's result as the SDK returned it, read the way an agent reads it (agent access 10.1): the error flag and
/// the code that leads the text mirror.
struct ToolCallAnswer: Sendable, Equatable {
    /// Whether the result is `isError`.
    let isError: Bool
    /// The first word of the first text block (an error's code).
    let leadingCode: String

    /// The answer a test expects.
    init(isError: Bool, leadingCode: String) {
        self.isError = isError
        self.leadingCode = leadingCode
    }

    /// The answer of the SDK's `call_tool` result.
    init(_ result: JSONView) {
        isError = (try? result.decode(Bool.self, at: "is_error")) == true
        let text = (try? result.member("content").elements().first?.decode(String.self, at: "text")) ?? ""
        leadingCode = String(text.prefix { $0.isLetter || $0 == "_" })
    }
}

/// Why a scenario could not be set up.
enum MCPScenarioFailure: Error, Equatable {
    /// A new client's first call was not refused as unapproved; its code.
    case firstCallNotRefused(String)
    /// The test needs the app host running, and the scenario's owner is the agent.
    case noRunningApp
    /// Every scratch room of the world was taken; how many it holds.
    case scratchRoomsTaken(Int)
}

/// Signals nobody hears: the scenario writes the preference as the app would, before any host listens.
private final class SilentSignals: ProcessSignals {
    /// Posts nothing.
    func post(_ signal: FabricStore.ProcessSignal) {}

    /// Nothing arrives.
    func incoming() -> TrackedStream<FabricStore.ProcessSignal> {
        let pair = TrackedStream.makeStream(of: FabricStore.ProcessSignal.self)
        pair.continuation.finish()
        return pair.stream
    }
}
