import FabricCore
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricWork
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
    /// The fault every host the scenario launches runs with where it acts (`HostSeededFault`), `nil` for none.
    let seeded: HostSeededFault?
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
    /// The room a case's plain-room role binds to instead of the world's plain room, set by a generic test that runs the
    /// cases over another room (AA-G15's long-message room); `nil` for the plain room.
    private let plainRoleStandIn = Mutex<RoomId?>(nil)
    /// The marker text every setup value carries, set by AA-G17's oracle (`markSetupValues(with:)`); `nil` for none.
    private let setupMarker = Mutex<String?>(nil)
    /// How the scenario started.
    let start: ScenarioStart
    /// The parts of the world built on demand, the nio peers and the device pool (`WorldParts`).
    let parts: WorldParts

    /// A scenario's parts.
    private init(
        rig: ProcessRig, start: ScenarioStart, catalog: ServedCatalog, seeded: HostSeededFault?, world: StandardWorld, parts: WorldParts,
        agent: ProcessRigHost, port: UInt16, app: ProcessRigHost?
    ) {
        self.rig = rig
        self.start = start
        owner = start.owner
        self.parts = parts
        self.catalog = catalog
        self.seeded = seeded
        self.world = world
        serving = Mutex(AgentServing(host: agent, port: port))
        self.app = Mutex(app)
    }

    /// Runs `body` on a fresh scenario: agent access turned on as Settings writes it, the agent host serving `catalog`,
    /// alice signed in and the rest of the standard world built at the server as `start` says, with the parts of
    /// `world` built too, and the hosts running that `start` names; the rig is settled before `body` runs, and the
    /// world's nio peers are closed after it.
    ///
    /// The world is built at the server before the owning host's first sync reads it: alice signs in through a host
    /// (the app for `.appSignedIn`, the agent otherwise), and the owner then starts afresh (`.appSignedIn`, `.agentOwns`)
    /// or launches after it (`.agentSignedInThenApp`), so no room of the world is still on its way to the owner when
    /// `body` runs (a settle cannot see news tuwunel has not answered a long poll with yet). Under `.appSignedIn` the agent
    /// host starts only after the app owns the account, so it never owns her account, as in production while the app
    /// runs: it reads her homeserver's clock itself (CR-W12-114). A part no scenario asked for is built when a case first
    /// names it (`WorldParts`), and a settle then carries its news to the owner.
    ///
    /// The default start is `ScenarioStart.standard`.
    static func with<Result: Sendable>(
        start: ScenarioStart = .standard, catalog: ServedCatalog = .production, world parts: Set<WorldPart> = [],
        accounts: WorldAccounts = .one, test: String = #function, file: String = #fileID, isolation: isolated (any Actor)? = #isolation,
        _ body: (MCPScenario) async throws -> Result
    ) async throws -> Result {
        try await ProcessRig.with(test: test, file: file) { rig in
            let second = try await accounts.secondServer(test: test, file: file)
            if let second {
                rig.addServer(named: second.serverName, second)
            }
            let preferences = try await DevicePreferences.open(FabricPaths(root: rig.root), profile: .host, signals: SilentSignals())
            try await preferences.setAgentAccess(.on)
            let agent: ProcessRigHost
            let world: StandardWorld
            let running: ProcessRigHost?
            let built: WorldParts
            let seeded = catalog.seeded ?? HostSeededFault.switchedOn
            let appArguments = catalog.registrations + HostSeededFault.arguments(seeded, for: .app)
            let agentArguments = catalog.arguments + HostSeededFault.arguments(seeded, for: .agent)
            switch start {
            case .appSignedIn:
                let signingIn = try await rig.launch(.app, arguments: appArguments)
                (world, built) = try await StandardWorld.build(on: rig, through: signingIn, parts: parts, second: second)
                try await rig.settle()
                try await signingIn.quit()
                running = try await rig.launch(.app, arguments: appArguments)
                try await rig.settle()
                agent = try await rig.launch(.agent, arguments: agentArguments)
            case .agentSignedInThenApp:
                agent = try await rig.launch(.agent, arguments: agentArguments)
                (world, built) = try await StandardWorld.build(on: rig, through: agent, parts: parts, second: second)
                try await rig.settle()
                running = try await rig.launch(.app, arguments: appArguments)
            case .agentOwns:
                let signingIn = try await rig.launch(.agent, arguments: agentArguments)
                (world, built) = try await StandardWorld.build(on: rig, through: signingIn, parts: parts, second: second)
                try await rig.settle()
                try await signingIn.quit()
                agent = try await rig.launch(.agent, arguments: agentArguments)
                running = nil
            }
            let port = try await AccessServerStart.of(agent).port
            try await rig.settle()
            let scenario = MCPScenario(
                rig: rig, start: start, catalog: catalog, seeded: seeded, world: world, parts: built, agent: agent, port: port, app: running)
            let outcome: Swift.Result<Result, any Error>
            do {
                outcome = .success(try await body(scenario))
            } catch {
                outcome = .failure(error)
            }
            await built.close()
            return try outcome.get()
        }
    }

    /// Runs `body` on a fresh scenario whose account `owner` owns: the app after `ScenarioStart.standard`, the agent
    /// after `.agentOwns`; for the command scenarios parameterised over `MCPOwner.allCases` (agent access 17.4).
    static func with<Result: Sendable>(
        owner: MCPOwner, catalog: ServedCatalog = .production, world parts: Set<WorldPart> = [], accounts: WorldAccounts = .one,
        test: String = #function, file: String = #fileID, isolation: isolated (any Actor)? = #isolation, _ body: (MCPScenario) async throws -> Result
    ) async throws -> Result {
        try await with(start: ScenarioStart.owned(by: owner), catalog: catalog, world: parts, accounts: accounts, test: test, file: file, body)
    }

    /// A new client approved at `scope` on alice's account through the app's writer (agent access 4.4, 4.5): its first
    /// call records its request and is refused, the rig settles so the request row is written, the app host's `approveAgentClient` line approves it as the approval
    /// sheet does, with "Include encrypted conversations" as `encrypted` says (on by default, 4.2) and the ask options as
    /// `asks` says (every one on by default, as the sheet starts),
    /// the agent reads the new grant on the change of access the app posts, and the client connects again. Each client
    /// gets its own identity.
    ///
    /// With `profile`, the client connects in the profile's era with its declarations (17.3's `ClientProfile`), and
    /// `era` is not read. With `accounts`, the grant covers those accounts only, as the sheet's account checkboxes
    /// leave them (4.2); every account the request verifies on otherwise. With `consented`, the grant consents to those
    /// classes only, each one `scope` admits, as an older release whose catalog offered fewer classes left it (4.2's
    /// "No silent widening"; W12.7i); without it, to every class `scope` admits, as the approval sheet's sentence does.
    func client(
        _ scope: GrantScope, era: MCPClientEra = .modern, profile: ClientProfile? = nil, encrypted: EncryptedConversations = .included,
        accounts: [AccountKey]? = nil, consented: Set<ActionClass>? = nil, pushes: PushEvents = .off, asks: AskChoices = .everything,
        form: GrantForm = .current
    ) async throws -> MCPClientPeer {
        let identity = approved.withLock { count in
            count += 1
            return Self.identity(number: count)
        }
        let era = profile?.era ?? era
        let declaration = profile?.declaration
        let channel = profile?.channel ?? false
        let requester = try await connect(as: identity, era: era, declaring: declaration, channel: channel)
        let refused = ToolCallAnswer(try await requester.callTool("get_operation", arguments: ["operation": "op_AAAAAAAAAAAAAAAAAAAAAA"]))
        try await requester.disconnect()
        guard refused == ToolCallAnswer(isError: true, leadingCode: "client_not_approved") else {
            await requester.stop()
            throw MCPScenarioFailure.firstCallNotRefused(refused.leadingCode)
        }
        try await rig.settle()
        try await withApp { app in
            var options: JSONObject = ["encrypted": .string(encrypted.rawValue), "pushes": .string(pushes.rawValue)]
            for (name, kind) in Self.askNames {
                options[JSONKey(name)] = .string(asks[kind].rawValue)
            }
            var approval: JSONObject = ["client": .string(identity), "scope": .string(scope.rawValue), "options": .object(options)]
            if let accounts {
                approval["accounts"] = .array(accounts.map { .string($0.rawValue) })
            }
            if let consented {
                approval["consented"] = .array(consented.map(\.rawValue).sorted().map(JSONValue.string))
            }
            _ = try await app.command("approveAgentClient", .object(approval))
            if case .first = form {
                // As a build before the six asks stored it: the same options, resealed in the first form.
                _ = try await app.command(
                    "setAgentGrantOptions",
                    ["client": .string(identity), "account": .string(world.alice.key.rawValue), "options": .object(options), "form": "first"])
            }
        }
        try await rig.settle()
        try await connect(requester, as: identity, era: era, declaring: declaration, channel: channel)
        return requester
    }

    /// The host's names of the ask options (`approveAgentClient`'s `options`).
    static let askNames: [(String, AskKind)] = [
        ("newPeople", .newPeople), ("creating", .creating), ("joining", .joining), ("invitations", .invitations), ("renaming", .renaming),
        ("displayName", .displayName),
    ]

    /// Sets one ask option of the client `client(_:)` approved last on alice's account through the app's writer, as the
    /// app's section in Settings › Agents does (agent access 4.2), keeping the others as `asks` holds them; settles.
    func setAsks(_ asks: AskChoices) async throws {
        let identity = lastApprovedIdentity
        var options: JSONObject = [:]
        for (name, kind) in Self.askNames {
            options[JSONKey(name)] = .string(asks[kind].rawValue)
        }
        try await withApp { app in
            _ = try await app.command(
                "setAgentGrantOptions", ["client": .string(identity), "account": .string(world.alice.key.rawValue), "options": .object(options)])
        }
        try await rig.settle()
    }

    /// The grant options of the client `client(_:)` approved last on alice's account, through the app's writer as the
    /// app's section in Settings > Agents writes them (agent access 4.2): the push option as `pushes` says, every other
    /// option at its default; settles, so the agent reads the new grant.
    func setPushes(_ pushes: PushEvents) async throws {
        let identity = lastApprovedIdentity
        let account = world.alice.key.rawValue
        try await withApp { app in
            _ = try await app.command(
                "setAgentGrantOptions", ["client": .string(identity), "account": .string(account), "options": ["pushes": .string(pushes.rawValue)]])
        }
        try await rig.settle()
    }

    /// Review for the client `client(_:era:)` approved last (agent access 4.2), through the app's writer as the "New
    /// abilities to review" sheet does: each of its grants consents to every class its scope admits.
    func reviewLastClient() async throws {
        let identity = lastApprovedIdentity
        try await withApp { app in
            _ = try await app.command("reviewAgentClient", ["client": .string(identity)])
        }
        try await rig.settle()
    }

    /// The identity of the client `client(_:era:)` approved last, for a second connection of the same client.
    var lastApprovedIdentity: String {
        Self.identity(number: approved.withLock { $0 })
    }

    /// The identity of the `number`th approved client.
    private static func identity(number: Int) -> String {
        number == 1 ? "claude-test" : "claude-test-\(number)"
    }

    /// A client of `identity` connected through the shipped relay, approved or not, in a peer started ahead
    /// (`WarmMCPPeers`).
    func connect(
        as identity: String, era: MCPClientEra = .modern, declaring: MCPClientDeclaration? = nil, channel: Bool = false
    ) async throws -> MCPClientPeer {
        let client = try await WarmMCPPeers.shared.take()
        do {
            try await connect(client, as: identity, era: era, declaring: declaring, channel: channel)
        } catch {
            await client.stop()
            throw error
        }
        return client
    }

    /// Connects `client`, a peer that holds no connection now, as `identity` through the shipped relay: a new relay
    /// process and a new MCP session, in the peer process that served an earlier connection, so a client's approval
    /// starts one SDK process, not two. The peer's schema oracle keeps validating every line of both connections.
    func connect(
        _ client: MCPClientPeer, as identity: String, era: MCPClientEra, declaring: MCPClientDeclaration?, channel: Bool = false
    ) async throws {
        let port = serving.withLock { $0.port }
        try await client.connect(.relay(host: try HostBinary.built.url(), port: port, identity: identity, channel: channel), era: era, declaring: declaring)
    }

    /// A client of `identity` connected through the shipped relay that declares form elicitation and answers every
    /// form with `answer` (`accept` or `decline`), approved or not.
    func connect(as identity: String, era: MCPClientEra = .modern, answeringForms answer: String) async throws -> MCPClientPeer {
        let client = try await MCPClientPeer.start()
        let port = serving.withLock { $0.port }
        try await client.connect(.relay(host: try HostBinary.built.url(), port: port, identity: identity), era: era, answeringForms: answer)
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

    /// Binds every later case's plain-room role to `room` instead of the world's plain room (AA-G15 runs the cases over
    /// the long-message room this way).
    func bindPlainRole(to room: RoomId) {
        plainRoleStandIn.withLock { $0 = room }
    }

    /// The room a case's plain-room role binds to: the world's plain room unless `bindPlainRole(to:)` moved it.
    var plainRoleRoom: RoomId {
        plainRoleStandIn.withLock { $0 } ?? world.plainRoom
    }

    /// Makes every later setup value carry `marker` (AA-G17, `UntrustedPosition.setupValue`): what a case's setup writes
    /// and its tool reads back is then a marker the oracle looks for, with no change to the case.
    func markSetupValues(with marker: String) {
        setupMarker.withLock { $0 = marker }
    }

    /// The marker text setup values carry, `nil` unless AA-G17's oracle set one.
    var setupValueMarker: String? {
        setupMarker.withLock { $0 }
    }

    /// The app host while it runs (always under `.app`), `nil` while none does: a test that puts a rule on its listener
    /// before the app acts on an answer, or hostile text in what it syncs, takes it with `#require`.
    var runningApp: ProcessRigHost? {
        app.withLock { $0 }
    }

    /// The agent host that serves the clients now.
    var agent: ProcessRigHost {
        serving.withLock { $0.host }
    }

    /// Quits the agent host and launches another on the same root, which serves on a new port and remembers nothing the
    /// first held in memory; settles once it listens. The app host, while it runs, goes on owning alice's account, and
    /// the new agent host observes it as the first did (an observing agent host exits on `quit`, CR-W12-114); with no
    /// app the new agent host owns it. Clients connected before are cut off; connect again. A quit, not a kill, since
    /// crash safety is checked by in-process fault injection (docs/TESTING.md rule 5).
    ///
    /// With `recreatingAgentStore`, `agent.sqlite` and its journal files are removed while no agent host runs, so the
    /// new agent starts with an empty status store, as a damaged one is recreated (agent access 11).
    func restartAgentAlone(recreatingAgentStore: Bool = false) async throws {
        try await agent.quit()
        if recreatingAgentStore {
            let store = FabricPaths(root: rig.root).agentStore
            for suffix in ["", "-wal", "-shm"] {
                let file = URL(filePath: store.path(percentEncoded: false) + suffix)
                if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                    try FileManager.default.removeItem(at: file)
                }
            }
        }
        let restarted = try await rig.launch(.agent, arguments: catalog.arguments + HostSeededFault.arguments(seeded, for: .agent))
        let port = try await AccessServerStart.of(restarted).port
        serving.withLock { $0 = AgentServing(host: restarted, port: port) }
        try await rig.settle()
    }

    /// The parked-intent sheet's Retry for alice's operation `operation` (its command in hex), through the app host's
    /// `answerParkedIntent` line, which writes the answer with the owner's writer as the sheet does (agent access 4.7);
    /// settles after.
    func answerParkedIntent(operation: String) async throws {
        let account = world.alice.key.rawValue
        try await withApp { app in
            _ = try await app.command("answerParkedIntent", ["account": .string(account), "operation": .string(operation), "answer": "retry"])
        }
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

    /// The open steps of alice's account as each one's sheet draws it (agent access 4.7), oldest first, read through the
    /// agent host's `accessSteps` probe: the step's id in hex, and its prepared command's Fabric line and labelled rows,
    /// which the kind's preview gives.
    func stepSheets() async throws -> [StepSheetReading] {
        let answer = try await agent.command("probe", ["probe": "accessSteps", "account": .string(world.alice.key.rawValue)])
        return try answer.member("steps").elements().map { step in
            let prepared = try? step.member("prepared")
            var rows: [String: String] = [:]
            for row in (try? prepared?.member("rows").elements()) ?? [] {
                rows[try row.decode(String.self, at: "label")] = try row.decode(String.self, at: "value")
            }
            return StepSheetReading(step: try step.decode(String.self, at: "step"), stepLine: try? prepared?.decode(String.self, at: "stepLine"), rows: rows)
        }
    }

    /// Answers the step `step` on alice's account as the step sheet's Allow (`allow`) or Don't Allow does, through the
    /// app host's `answerAgentStep` line (the app's writer), and settles.
    /// It answers what became of the answer, as the card says it: `recorded`, or `withdrawn`, `lapsed` or `answered` for
    /// an ask that no longer waited.
    @discardableResult
    func answerStep(_ step: String, allow: Bool) async throws -> String {
        let outcome = Mutex("")
        try await withApp { app in
            let answered = try await Self.answer(step, allow: allow, on: world.alice.key, through: app)
            outcome.withLock { $0 = answered }
        }
        try await rig.settle()
        return outcome.withLock { $0 }
    }

    /// Answers `step` as `answerStep(_:allow:)` does, under `.app`, and returns once the app host consumed the news the
    /// allowed command made at the server (a member or state event the kind's status waits to see): the app's long poll
    /// parked before the answer is the one that news answers, since nothing else changes at the server meanwhile, so the
    /// wait ends on that answer and never on time.
    ///
    /// It waits for that news only once the settle after the answer shows the server accepted a state-changing request
    /// of the app's: when the command was never sent, or the server refused it, no news comes and the poll would stay
    /// parked, so the helper fails at once with what the listener saw instead of blocking until the MCP peer's read
    /// timeout.
    func answerStepAndReadItsNews(_ step: String) async throws {
        guard let running = app.withLock({ $0 }) else {
            try await answerStepWithoutRunningApp(step)
            return
        }
        try await rig.settle()
        let poll = try await running.parkedPoll()
        let mark = try await running.listener.logMark()
        try await Self.answer(step, allow: true, on: world.alice.key, through: running)
        try await rig.settle()
        let writes = try await running.listener.finishedLog(since: mark) { $0.method != "GET" && $0.path != SystemSync.path }
        guard writes.contains(where: { (200..<300).contains($0.status ?? 0) }) else {
            throw MCPScenarioFailure.noAcceptedRequest(writes.map { "\($0.method) \($0.path) \($0.status.map(String.init) ?? "-")" })
        }
        try await running.waitForAnswer(to: poll)
        try await rig.settle()
    }

    /// Makes `change` at the server (as a counterpart would, never through a host) and returns once the host that owns
    /// alice's account (the app while it runs, else the agent) consumed its news: the owner's long poll parked before the
    /// change is the one its news answers. A change the server refuses throws from `change` itself, so nothing waits on
    /// news that cannot come.
    func atServer(_ change: () async throws -> Void) async throws {
        let running = app.withLock({ $0 }) ?? agent
        try await rig.settle()
        let poll = try await running.parkedPoll()
        try await change()
        try await rig.settle()
        try await running.waitForAnswer(to: poll)
        try await rig.settle()
    }

    /// Where each running host's listener log stands now, so `stateChangingRequests(since:)` reads only what came after.
    func requestMark() async throws -> RequestMark {
        var marks: [String: Int] = [:]
        for host in runningHosts() {
            marks[host.name] = try await host.listener.logMark()
        }
        return RequestMark(byHost: marks)
    }

    /// Every state-changing request (any method but `GET`, `/sync` and the reads sent as `POST` excepted) that alice's
    /// running hosts sent since `mark`, as `"<method> <path>"`, once each finished: "no request" in a test is this list
    /// being empty. A host launched after the mark counts from its first request.
    func stateChangingRequests(since mark: RequestMark) async throws -> [String] {
        var requests: [String] = []
        for host in runningHosts() {
            let entries = try await host.listener.finishedLog(since: mark.byHost[host.name] ?? 0) { entry in
                entry.method != "GET" && entry.path != SystemSync.path && !Self.readsByPost.contains(entry.path)
            }
            requests += entries.map { "\($0.method) \($0.path)" }
        }
        return requests
    }

    /// The client-server API's reads a client sends as `POST`, which change nothing at the server: a filtered page of
    /// the public room directory (`list_public_rooms.yaml`), the user directory's search (`search_user_directory`) and
    /// the device keys query (`keys.yaml` `/keys/query`), which the app's device tracking sends in the background
    /// whenever a sync names a changed device list, also while a read-only tool's call is in flight.
    static let readsByPost: Set<String> = [
        "/_matrix/client/v3/publicRooms", "/_matrix/client/v3/user_directory/search", "/_matrix/client/v3/keys/query",
    ]

    /// The hosts running now: the serving agent and, while it runs, the app.
    private func runningHosts() -> [ProcessRigHost] {
        [agent] + (app.withLock { $0 }.map { [$0] } ?? [])
    }

    /// The member events of `user` in `room`, oldest first, each as its `membership`, as alice reads the room's newest
    /// 100 events at the server: "changes exactly once" in a test is one more entry than before.
    func memberEvents(of user: UserId, in room: RoomId) async throws -> [String] {
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: ["dir": "b", "limit": "100"]),
            as: world.alice.user
        ).requiring(status: 200..<300, path: "messages")
        let chunk = try response.document().root.member("chunk").elements()
        return chunk.reversed().compactMap { event in
            guard (try? event.decode(String.self, at: "type")) == "m.room.member", (try? event.decode(String.self, at: "state_key")) == user.rawValue else {
                return nil
            }
            return try? event.member("content").decode(String.self, at: "membership")
        }
    }

    /// Opens the app as the person does while the agent host owns alice's account and serves its clients: launches an
    /// app host on the rig, settles, and requires that host to own her account then, the agent host having yielded it and
    /// serving on as an observer of the app's commits (backbone 3.3, CR-W12-114). The settle carries the hand-over: the
    /// agent's yield ends with a last pass bounded on the rig's clocks, which only a settle moves, so a wait for the app's
    /// `owning` event before it would wait forever. Clients connected to the agent host stay connected. From here the
    /// scenario runs as under `.app`: answers go through this app host (`runningApp`), and `quitApp()` hands the
    /// account back to the agent. Only while no app host runs (under `.agent`).
    func takeOverWithApp() async throws {
        guard app.withLock({ $0 }) == nil else {
            throw MCPScenarioFailure.appAlreadyRunning
        }
        let launched = try await rig.launch(.app, arguments: catalog.registrations + HostSeededFault.arguments(seeded, for: .app))
        app.withLock { $0 = launched }
        try await rig.settle()
        let states = launched.ownership(of: world.alice.key).map(\.state)
        guard states.last == "owning" else {
            throw MCPScenarioFailure.appDidNotTakeOver(states)
        }
    }

    /// Quits the running app host, so the agent host owns alice's account from then on as it does once the app is
    /// closed; settles. Only under `.app`.
    func quitApp() async throws {
        guard let running = app.withLock({ $0 }) else {
            throw MCPScenarioFailure.noRunningApp
        }
        try await running.quit()
        app.withLock { $0 = nil }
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

    /// The `answerAgentStep` line, answering what became of the answer.
    @discardableResult
    private static func answer(_ step: String, allow: Bool, on account: AccountKey, through app: ProcessRigHost) async throws -> String {
        let answer = try await app.command("answerAgentStep", ["step": .string(step), "account": .string(account.rawValue), "allow": .bool(allow)])
        return (try? answer.decode(String.self, at: "outcome")) ?? ""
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

    /// After a counterpart acted at the server (a message, an invitation, a rename): settles, so the owner has read the
    /// news, then moves every clock past the owner's commit-signal window (`CommitSignalPoster.window`, backbone 2.5)
    /// and settles again, so an agent that observes the app's commits has heard of them too (on the rig's manual clocks
    /// the signal goes only when the window ends).
    func counterpartActed() async throws {
        try await rig.settle()
        try await rig.advance(by: CommitSignalPoster.window)
        try await rig.settle()
    }

    /// Runs a counterpart's `action` at the server, then `counterpartActed()`; answers what the action answered.
    func counterpart<Value: Sendable>(
        isolation: isolated (any Actor)? = #isolation, _ action: () async throws -> Value
    ) async throws -> Value {
        let value = try await action()
        try await counterpartActed()
        return value
    }

    /// Under `.agent`, answers `step` as the step sheet's Allow does through an app host launched for it, which takes
    /// alice's account over while it runs, and returns once a state-changing request of the app's or the agent's was
    /// accepted after the answer and the agent owns the account again (agent access 17.4's step driver under
    /// `MCPOwner.agent`). When no host sent an accepted request, it fails at once with what the listeners logged.
    private func answerStepWithoutRunningApp(_ step: String) async throws {
        try await rig.settle()
        let mark = try await requestMark()
        let launched = try await rig.launch(.app, arguments: HostSeededFault.arguments(seeded, for: .app))
        try await rig.settle()
        let appMark = try await launched.listener.logMark()
        let agentMark = try await agent.listener.logMark()
        try await Self.answer(step, allow: true, on: world.alice.key, through: launched)
        try await rig.settle()
        let accepted: (FaultProxy, Int) async throws -> [String] = { listener, since in
            try await listener.finishedLog(since: since) { $0.method != "GET" && $0.path != SystemSync.path }
                .filter { (200..<300).contains($0.status ?? 0) }.map { "\($0.method) \($0.path)" }
        }
        let writes = try await accepted(launched.listener, appMark) + accepted(agent.listener, agentMark)
        try await launched.quit()
        try await rig.settle()
        guard !writes.isEmpty else {
            throw MCPScenarioFailure.noAcceptedRequest(try await stateChangingRequests(since: mark))
        }
    }

    /// Runs `body` with the app host: the running one under `.app`; under `.agent` one launched for it and quit after,
    /// so the agent owns the account again.
    private func withApp(_ body: (ProcessRigHost) async throws -> Void) async throws {
        if let running = app.withLock({ $0 }) {
            try await body(running)
            return
        }
        let launched = try await rig.launch(.app, arguments: catalog.registrations + HostSeededFault.arguments(seeded, for: .app))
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
    /// No app runs: an agent host signed alice in and quit, and the serving agent host owns her account.
    case agent
}

/// How a scenario starts (agent access 2.4, 17.3): which host signs alice in and which owns her account when the body
/// runs, as one value, so an owner and a sign-in that contradict each other cannot be written.
enum ScenarioStart: Sendable, CaseIterable {
    /// Production's state: alice signed in through the app before the agent started; the app runs and owns her account,
    /// and the agent never owned it.
    case appSignedIn
    /// alice signed in through the agent, which owned her account until the app launched and took it over; the app runs
    /// and owns it.
    case agentSignedInThenApp
    /// alice signed in through an agent that quit; another agent owns her account and no app runs.
    case agentOwns

    /// The default start: the production state, which the agent's own homeserver clock for an account it does not own
    /// allows (W12.7o, CR-W12-114).
    static let standard: ScenarioStart = .appSignedIn

    /// Who owns alice's account when the body runs.
    var owner: MCPOwner {
        switch self {
        case .appSignedIn, .agentSignedInThenApp: .app
        case .agentOwns: .agent
        }
    }

    /// The start whose owner is `owner`: `standard` for the app, `.agentOwns` for the agent.
    static func owned(by owner: MCPOwner) -> ScenarioStart {
        switch owner {
        case .app: standard
        case .agent: .agentOwns
        }
    }
}

/// The scope a client is approved at (agent access 4.2), as `approveAgentClient` names it.
enum GrantScope: String, Sendable {
    /// Read Only.
    case read
    /// Read and Send.
    case readAndSend
}

/// The catalog the agent host serves (agent access 7, 17.3): production's (`--agent-access on`) or production's followed
/// by the fixtures' (`--agent-access fixtures`), the latter also with a seeded fault switched on for the scenario
/// (`--seeded-fault`, 17.5; `HostSeededFault` says which hosts get it).
enum ServedCatalog: Sendable {
    /// The catalog that ships.
    case production
    /// Production's tools, then `FabricAgentAccessFixtures`'.
    case withFixtures
    /// `withFixtures` with this fault seeded in the hosts it acts in, so a generic test is shown failing on it.
    case withFixturesSeeding(HostSeededFault)

    /// The fault this catalog seeds, `nil` for none.
    var seeded: HostSeededFault? {
        guard case .withFixturesSeeding(let fault) = self else {
            return nil
        }
        return fault
    }

    /// The agent host's options: the catalog it serves, and the kinds every host of the scenario registers (its seeded
    /// fault is `HostSeededFault.arguments`').
    var arguments: [String] {
        let access =
            switch self {
            case .production: "on"
            case .withFixtures, .withFixturesSeeding: "fixtures"
            }
        return ["--agent-access", access, "--access-port", "any", "--presenter-authorization", "authorized"] + registrations
    }

    /// The kinds every host of the scenario registers, the app host's too: this build's, and with the fixture catalog
    /// the fixture kinds after them (`--registrations fixtures`, CR-W12-113), so whichever host owns the account runs a
    /// fixture's commands.
    var registrations: [String] {
        switch self {
        case .production: []
        case .withFixtures, .withFixturesSeeding: ["--registrations", "fixtures"]
        }
    }
}

/// The world a scenario starts with (agent access 17.3): alice signed in through a host, and, built at the server as the
/// counterpart's side, bob and carol (tenant users), a plain room bob created and both joined, a room bob created whose
/// power levels separate the moderation powers, and a pool of scratch rooms alice created and bob joined, for cases
/// that write. It records every identifier it made, so oracles compare.
struct StandardWorld: Sendable {
    /// Alice's account, signed in on the rig's root.
    let alice: SystemAccount
    /// Bob, who shares the plain room, the separated room and the scratch rooms with alice.
    let bob: TestAccount
    /// Carol, who shares only the separated room with alice.
    let carol: TestAccount
    /// The plain (unencrypted) room bob created and alice joined, where alice holds no power.
    let plainRoom: RoomId
    /// A room bob created, alice and carol joined, whose power levels separate the powers (`SeparatedPowers`): alice holds
    /// the middle level, at which she may invite and kick and may not ban or redact.
    let separatedRoom: RoomId
    /// Rooms alice created and bob joined, each handed to one case (`MCPScenario.scratchRoom()`).
    let scratchRooms: [RoomId]
    /// alice2, the account on the second server (`WorldAccounts.twoAccounts`), signed in on the rig's root; `nil` with
    /// one account.
    var alice2: SystemAccount? = nil
    /// The second server, behind a listener of each host's own (`ProcessRigHost.otherListeners`); `nil` with one account.
    var secondServer: TestTenant? = nil

    /// How many scratch rooms a world holds.
    static let scratchRoomCount = 2

    /// Signs alice in through `host`, builds the base at the server and the `parts` asked for (`WorldParts`), and returns
    /// the world with its parts.
    /// With `second`, alice2 is registered there and signed in through `host` too.
    static func build(
        on rig: ProcessRig, through host: ProcessRigHost, parts: Set<WorldPart>, second: TestTenant? = nil
    ) async throws -> (StandardWorld, WorldParts) {
        var world = try await build(on: rig, through: host)
        if let second {
            world.alice2 = try await rig.signIn(try await second.registerUser(prefix: "alice2"), through: host)
            world.secondServer = second
        }
        let built = WorldParts(rig: rig, world: world)
        do {
            for part in WorldPart.allCases where parts.contains(part) {
                try await built.build(part)
            }
        } catch {
            await built.close()
            throw error
        }
        return (world, built)
    }

    /// Signs alice in through `host` and builds the base at the server.
    static func build(on rig: ProcessRig, through host: ProcessRigHost) async throws -> StandardWorld {
        let alice = try await rig.signIn("alice", through: host)
        let bob = try await rig.tenant.registerUser(prefix: "bob")
        let carol = try await rig.tenant.registerUser(prefix: "carol")
        let plainRoom = try await rig.room(createdBy: bob, joining: [alice.user])
        let separatedRoom = try await SeparatedPowers.room(on: rig, createdBy: bob, alice: alice.user, carol: carol)
        var scratchRooms: [RoomId] = []
        for _ in 0..<scratchRoomCount {
            scratchRooms.append(try await rig.room(createdBy: alice.user, joining: [bob]))
        }
        return StandardWorld(alice: alice, bob: bob, carol: carol, plainRoom: plainRoom, separatedRoom: separatedRoom, scratchRooms: scratchRooms)
    }
}

/// The accounts a scenario's world signs in (agent access 7.8, 17.3): alice alone, or alice and alice2 on a second
/// tuwunel server, each server behind a listener of each host's own, so a test rewrites one server's facts at its
/// listener and leaves the other's (`StandardWorld(.twoAccounts)`).
enum WorldAccounts: Sendable, Equatable {
    /// alice only.
    case one
    /// alice, and alice2 on the second server.
    case twoAccounts

    /// The second server's name.
    static let secondServerName = "second.fabric.test"

    /// A tenant of the second server for `.twoAccounts`, `nil` for `.one`.
    func secondServer(test: String, file: String) async throws -> TestTenant? {
        switch self {
        case .one: nil
        case .twoAccounts: try await ServerFarm.shared.tenant(ServerConfiguration(serverName: Self.secondServerName), test: test, file: file)
        }
    }
}

/// The separated room's power levels (agent access 7.9, AA-S30): bob the creator (above every level in room version 12,
/// which keeps creators out of `users`), alice 50; invite 0 and kick 50, at or below alice's level; ban and redact 75,
/// above it. So each `RoomGate.power` action holds or is refused by its own key, and a
/// gate that reads the wrong key gives the wrong answer for at least one of them.
enum SeparatedPowers {
    /// Alice's level.
    static let alice: Int64 = 50
    /// The `invite` level.
    static let invite: Int64 = 0
    /// The `kick` level.
    static let kick: Int64 = 50
    /// The `ban` level.
    static let ban: Int64 = 75
    /// The `redact` level.
    static let redact: Int64 = 75

    /// The room: bob creates it with these levels and invites alice and carol, who join (alice only when `aliceJoins`).
    static func room(on rig: ProcessRig, createdBy bob: TestAccount, alice: TestAccount, carol: TestAccount, aliceJoins: Bool = true) async throws -> RoomId {
        let levels: JSONValue = [
            "users": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(alice.userID.rawValue), value: .number(JSONNumber(Self.alice)))])),
            "invite": .number(JSONNumber(invite)), "kick": .number(JSONNumber(kick)), "ban": .number(JSONNumber(ban)),
            "redact": .number(JSONNumber(redact)),
        ]
        let created = try await rig.tenant.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom",
                body: [
                    "name": .string(rig.tenant.name("Separated room")), "invite": [.string(alice.userID.rawValue), .string(carol.userID.rawValue)],
                    "power_level_content_override": levels,
                ]),
            as: bob
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        await rig.tenant.claim(room)
        for member in aliceJoins ? [alice, carol] : [carol] {
            _ = try await rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: member)
                .requiring(status: 200..<300, path: "join")
        }
        return room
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

/// A refused call's `app.fabric/error` object as the SDK hands it over in the result's `_meta` (agent access 10.1): the
/// code and the gate's fact (`power:ban:75/50`), so a test pins which fact refused it, not only the code.
struct ToolCallRefusal: Sendable, Equatable {
    /// The error code.
    let code: String
    /// The gate fact, `nil` when the error names none.
    let fact: String?

    /// The refusal a test expects.
    init(code: String, fact: String?) {
        self.code = code
        self.fact = fact
    }

    /// The refusal of the SDK's `call_tool` result; `nil` for a result that is no error or carries no error object.
    init?(_ result: JSONView) {
        guard (try? result.decode(Bool.self, at: "is_error")) == true, let error = try? result.member("meta").member("app.fabric/error"),
            let code = try? error.decode(String.self, at: "code")
        else {
            return nil
        }
        self.code = code
        fact = try? error.decode(String.self, at: "fact")
    }
}

/// Why a scenario could not be set up or driven.
enum MCPScenarioFailure: Error, Equatable {
    /// A new client's first call was not refused as unapproved; its code.
    case firstCallNotRefused(String)
    /// The test needs the app host running, and the scenario's owner is the agent.
    case noRunningApp
    /// The app is to take the account over from the agent, and an app host already runs.
    case appAlreadyRunning
    /// The app host launched to take the account over did not own it once the rig settled; its ownership states.
    case appDidNotTakeOver([String])
    /// Every scratch room of the world was taken; how many it holds.
    case scratchRoomsTaken(Int)
    /// After an Allow the server accepted no state-changing request of the app's, so no news can come; what the app's
    /// listener logged instead (method, path, status).
    case noAcceptedRequest([String])
}

/// One open step as its sheet draws it (`MCPScenario.stepSheets()`).
struct StepSheetReading: Sendable, Equatable {
    /// The step's id in hex, as its notice names it.
    let step: String
    /// The prepared command's Fabric line, `nil` for a value whose class needs no step or a step that submits nothing.
    let stepLine: String?
    /// The prepared command's preview rows, by label ("Change": "Ban").
    let rows: [String: String]
}

/// Where each host's listener log stood when a test took the mark, by host name (`MCPScenario.requestMark()`).
struct RequestMark: Sendable {
    /// The next log index of each host's listener.
    let byHost: [String: Int]
}

/// Signals nobody hears: a scenario writes a device preference as the app would, before any host listens.
final class SilentSignals: ProcessSignals {
    /// Posts nothing.
    func post(_ signal: FabricStore.ProcessSignal) {}

    /// Nothing arrives.
    func incoming() -> TrackedStream<FabricStore.ProcessSignal> {
        let pair = TrackedStream.makeStream(of: FabricStore.ProcessSignal.self)
        pair.continuation.finish()
        return pair.stream
    }
}

/// How a test's grant is stored: as this build writes it, or in the options' first form, as a build before the six asks
/// left it (`setAgentGrantOptions` with `"form": "first"`).
enum GrantForm: Sendable {
    /// This build's form.
    case current
    /// The first form.
    case first
}

extension AskChoices {
    /// Nothing asked: a grant whose owner turned every ask off, for the tests of what a tool does without asking.
    static let nothing = AskChoices(notAsked: Set(AskKind.allCases))

    /// Only `kinds` asked.
    static func only(_ kinds: AskKind...) -> AskChoices {
        AskChoices(notAsked: Set(AskKind.allCases).subtracting(kinds))
    }
}
