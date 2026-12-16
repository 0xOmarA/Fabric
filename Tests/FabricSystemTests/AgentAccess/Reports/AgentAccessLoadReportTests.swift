import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Synchronization
import Testing

/// AA-B3's and AA-B4's report legs (agent access 14; owner decision 18, docs/TESTING.md rule 4): an agent-role
/// `FabricHost` on the system clocks against tuwunel, owning alice's account, its clients approved through an app host
/// that then quits, measured over real time for the release report: `access.waiting` (four clients each in
/// `wait_for_events`, renewed as each answers, for ten minutes: the agent's CPU share and requests) and
/// `access.footprint` (eight clients after 1,000 mixed reads each, with a 50-second wait pending on each, renewed while
/// the reads run (the SDK's own request timeout ends a longer one), and one 4 MiB media read: the
/// agent's footprint sampled every second, its share over the no-client baseline read first, and how far it is from that
/// baseline a minute after the clients left). What gates AA-B3 is counted by
/// `PendingWaitCountTests` (FabricHostTests); nothing here fails on a number. Only a report run (`FABRIC_REPORT=1`)
/// runs it.
///
/// Not in this mix: AA-B4's three `fixture_upload`s of 12-megapixel pictures, which need the fixture catalog the
/// production agent does not serve; `attachmentPreparerDecodesWithinTheAgentsPixelLimit` covers their decode budget.
@Suite(.serialized, .scratchDirectory, .reportRun)
struct AgentAccessLoadReportTests {
    /// AA-B3 `access.waiting`: the CPU share of an agent whose four clients wait for events for ten minutes, in parts per
    /// million, and the waits answered over the window.
    @Test func pendingWaitsReport() async throws {
        // Arrange
        let window: Duration = .seconds(600)

        // Act
        let waiting = try await AccessLoadReportRun.waiting(clients: 4, window: window)

        // Assert
        #expect(waiting.answers >= 4)
        try ReportRun.record(
            try ReportFigure(
                scenario: "access.waiting.cpu", unit: .partsPerMillion, samples: [waiting.cpuPartsPerMillion], target: FigureTarget(.median, limit: 1_000)))
        try ReportRun.record(try ReportFigure(scenario: "access.waiting.answers", unit: .count, samples: [Int64(waiting.answers)]))
        try ReportRun.record(try ReportFigure(scenario: "access.waiting.requests", unit: .count, samples: [Int64(waiting.requests)]))
    }

    /// AA-B4 `access.footprint`: the agent's largest footprint sampled during the load, its share over the no-client
    /// baseline, and its distance from that baseline a minute after the clients disconnected, in bytes.
    @Test func footprintUnderLoadReport() async throws {
        // Arrange
        let clients = 8

        // Act
        let load = try await AccessLoadReportRun.footprint(clients: clients, calls: 1_000)

        // Assert
        #expect(load.mediaBytes == AccessLoadReportRun.mediaSize)
        try ReportRun.record(
            try ReportFigure(scenario: "access.footprint.peak", unit: .bytes, samples: [load.peak], target: FigureTarget(.median, limit: 40 * 1_048_576)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "access.footprint.share", unit: .bytes, samples: [load.peak - load.baseline], target: FigureTarget(.median, limit: 4 * 1_048_576)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "access.footprint.afterLeaving", unit: .bytes, samples: [load.afterLeaving - load.baseline],
                target: FigureTarget(.median, limit: 524_288)))
        try ReportRun.record(try ReportFigure(scenario: "access.footprint.baseline", unit: .bytes, samples: [load.baseline]))
    }
}

/// One load window of an agent-role host on the system clocks (agent access 14's AA-B3 and AA-B4 report legs).
enum AccessLoadReportRun {
    /// The media read's file: 4 MiB, the largest a read returns (9).
    static let mediaSize = 4 * 1_048_576

    /// Four clients each in `wait_for_events` (50 s, with a progress token), each renewed when it answers, for `window`.
    static func waiting(clients: Int, window: Duration) async throws -> AccessWaitingReport {
        try await withAgent(clients: clients, lifted: false, withWaiters: false, beforeClients: { _, _, _ in Int64(0) }) { scenario, agent, peers, _ in
            let ended = ContinuousClock.now.advanced(by: window)
            let measuring = Task { try await IdleMeasurement.measure(agent.pid, proxy: scenario.proxy, for: window) }
            let answers = try await withThrowingTaskGroup(of: Int.self) { group in
                for peer in peers {
                    group.addTask {
                        var answered = 0
                        while ContinuousClock.now < ended {
                            let call = try await peer.startCall("wait_for_events", arguments: ["timeout_seconds": 50])
                            _ = try await call.finish()
                            answered += 1
                        }
                        return answered
                    }
                }
                return try await group.reduce(0, +)
            }
            let idle = try await measuring.value
            return AccessWaitingReport(cpuPartsPerMillion: Int64(idle.cpuShare * 1_000_000), requests: idle.requests.count, answers: answers)
        }
    }

    /// The footprint mix: the no-client baseline after a minute idle, then `clients` clients each making `calls` mixed
    /// reads with a wait pending, one 4 MiB media read among them, the footprint sampled every second; then, a minute
    /// after they disconnected, the footprint again.
    static func footprint(clients: Int, calls: Int) async throws -> AccessFootprintReport {
        try await withAgent(clients: clients, lifted: true, withWaiters: true, beforeClients: { _, agent, _ in
            try await Task.sleep(for: .seconds(60))
            return try await agent.footprintReading().bytes
        }) { scenario, agent, peers, baseline in
            let room = try await Self.mediaRoom(scenario: scenario, owner: baseline.account)
            let sampling = Task {
                var peak: Int64 = 0
                while !Task.isCancelled {
                    peak = max(peak, (try? await agent.footprintReading().bytes) ?? 0)
                    try? await Task.sleep(for: .seconds(1))
                }
                return peak
            }
            let loading = LoadFlag()
            let waits = Task {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for peer in baseline.waiters {
                        group.addTask {
                            while loading.on {
                                _ = try await peer.startCall("wait_for_events", arguments: ["timeout_seconds": 50]).finish()
                            }
                        }
                    }
                    try await group.waitForAll()
                }
            }
            let conversation = JSONValue.string(room.rawValue)
            let mix: [(String, JSONObject)] = [
                ("list_accounts", [:]), ("list_conversations", [:]), ("get_conversation", ["conversation": conversation]),
                ("read_messages", ["conversation": conversation, "limit": 5]), ("get_my_profile", [:]),
            ]
            try await withThrowingTaskGroup(of: Void.self) { group in
                for peer in peers {
                    group.addTask {
                        for number in 0..<calls {
                            let (tool, arguments) = mix[number % mix.count]
                            _ = try await peer.callTool(tool, arguments: arguments)
                        }
                    }
                }
                try await group.waitForAll()
            }
            let page = try await peers[0].callTool("read_messages", arguments: ["conversation": conversation, "limit": 1]).member("structured")
            let uri = try page.member("messages").elements().first?.member("media").decode(String.self, at: "uri") ?? ""
            let read = try await peers[0].readResource(uri)
            let bytes = try read.member("contents").elements().first?.decode(Int.self, at: "bytes") ?? 0
            loading.end()
            try await waits.value
            sampling.cancel()
            let peak = await sampling.value
            for peer in peers + baseline.waiters {
                try await peer.disconnect()
                await peer.stop()
            }
            try await Task.sleep(for: .seconds(60))
            let after = try await agent.footprintReading().bytes
            return AccessFootprintReport(baseline: baseline.value, peak: peak, afterLeaving: after, mediaBytes: bytes)
        }
    }

    /// Runs `body` with an agent owning alice's account and `clients` clients approved Read Only through an app host that
    /// then quits, connected through the shipped relay, the per-client rate limits lifted when `lifted` (12.1: the
    /// footprint mix makes its 1,000 calls per client as fast as they answer, as AA-B8's throughput run does);
    /// `beforeClients` runs once the agent owns the account again and before any client connects.
    private static func withAgent<Value: Sendable, Result: Sendable>(
        clients: Int, lifted: Bool, withWaiters: Bool, beforeClients: @escaping @Sendable (SystemScenario, SystemHost, SystemAccount) async throws -> Value,
        _ body: @escaping @Sendable (SystemScenario, SystemHost, [MCPClientPeer], Baseline<Value>) async throws -> Result
    ) async throws -> Result {
        try await SystemScenario.with { scenario in
            let preferences = try await DevicePreferences.open(FabricPaths(root: scenario.root), profile: .host, signals: LocalOnlySignals())
            try await preferences.setAgentAccess(.on)
            let agent = try await scenario.launch(.agent, arguments: IdleAccess.on.arguments + (lifted ? ["--rate-limits", "lifted"] : []))
            let account = try await scenario.signIn("alice", through: agent)
            let owned = try await agent.waitForOwning(account.key)
            let listening = try await agent.next(event: "accessListening") { _ in true }
            guard let port = UInt16(exactly: try listening.data.decode(Int64.self, at: "port")) else {
                throw AccessServerStartFailure.failed("accessListening named no TCP port")
            }
            let identities = (0..<clients).map { "report-load-\($0)" }
            for identity in identities {
                let client = try await Self.connect(identity, port: port)
                _ = try await client.callTool("get_operation", arguments: ["operation": .string("op_" + String(repeating: "A", count: 22))])
                try await client.disconnect()
                await client.stop()
            }
            let app = try await scenario.launch(.app)
            let handedOver = try await app.waitForOwning(account.key, after: owned)
            for identity in identities {
                _ = try await app.command("approveAgentClient", ["client": .string(identity), "scope": "read"])
            }
            try await app.quit()
            _ = try await agent.waitForOwning(account.key, after: handedOver)
            let value = try await beforeClients(scenario, agent, account)
            var peers: [MCPClientPeer] = []
            for identity in identities {
                peers.append(try await Self.connect(identity, port: port))
            }
            var waiters: [MCPClientPeer] = []
            for identity in identities where withWaiters {
                waiters.append(try await Self.connect(identity, port: port))
            }
            return try await body(scenario, agent, peers, Baseline(value: value, account: account, waiters: waiters))
        }
    }

    /// A conversation of alice's whose newest message is a 4 MiB file she sent, plain, straight at tuwunel.
    private static func mediaRoom(scenario: SystemScenario, owner account: SystemAccount) async throws -> RoomId {
        let created = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": "Load"]), as: account.user
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        let data = Data(repeating: 0x41, count: mediaSize)
        let upload = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/media/v3/upload", upload: RawAdminRequest.Upload(data: data, contentType: "application/octet-stream")),
            as: account.user
        ).requiring(status: 200..<300, path: "upload")
        let url = try upload.document().root.decode(String.self, at: "content_uri")
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/load-file"
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .put, path: path,
                body: [
                    "msgtype": "m.file", "body": "load.bin", "filename": "load.bin", "url": .string(url),
                    "info": ["mimetype": "application/octet-stream", "size": .number(JSONNumber(Int64(mediaSize)))],
                ]), as: account.user
        ).requiring(status: 200..<300, path: "send")
        try await Task.sleep(for: .seconds(5))
        return room
    }

    /// A client of `identity` connected to the agent through the shipped relay.
    private static func connect(_ identity: String, port: UInt16) async throws -> MCPClientPeer {
        let client = try await MCPClientPeer.start()
        try await client.connect(.relay(host: try HostBinary.built.url(), port: port, identity: identity), era: .modern)
        return client
    }
}

/// Whether the footprint mix's reads still run, so its waits are renewed.
final class LoadFlag: Sendable {
    /// Whether the reads run.
    private let running = Mutex(true)

    /// Whether the reads still run.
    var on: Bool {
        running.withLock { $0 }
    }

    /// The reads ended.
    func end() {
        running.withLock { $0 = false }
    }
}

/// What `beforeClients` read, with alice's account.
struct Baseline<Value: Sendable>: Sendable {
    /// The value.
    let value: Value
    /// Alice's account.
    let account: SystemAccount
    /// A second connection of each client, which holds its waits: the MCP peer reads one command at a time, so a wait
    /// on the connection that makes the calls would hold them up.
    let waiters: [MCPClientPeer]
}

/// What AA-B3's report window measured.
struct AccessWaitingReport: Sendable {
    /// The agent's CPU share over the window, in parts per million.
    let cpuPartsPerMillion: Int64
    /// The requests the agent started over the window.
    let requests: Int
    /// The waits answered over the window.
    let answers: Int
}

/// What AA-B4's report run measured, in bytes.
struct AccessFootprintReport: Sendable {
    /// The agent's footprint after a minute idle, before any client connected.
    let baseline: Int64
    /// The largest footprint sampled during the load.
    let peak: Int64
    /// The footprint a minute after the clients disconnected.
    let afterLeaving: Int64
    /// The bytes the media read returned.
    let mediaBytes: Int
}
