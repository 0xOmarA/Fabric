import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-S28's 10,000-event soak of an agent-role `FabricHost` as release-report figures (backbone 9.1 agent rows,
/// PN 1.15; owner decision 18, docs/TESTING.md rule 4): the agent's footprint after every batch (target 40 MB for
/// every sample, read on the p99, which of 20 samples is the largest) and its CPU share over a 10-minute idle window
/// (target 0.1%). It replaces the deleted `AgentSoakBudgetTests`, whose readings were load-dependent oracles. What
/// gates the same rows is counted elsewhere: the resource census and idle-request tests of S-IDLE-RESIDUE (armed
/// timers, requests and rows after simulated hours, nothing left of a lease after a handover). The run still fails
/// when a batch is not placed or a handover does not complete. Only `scripts/test.sh report` runs it (`.reportRun`).
@Suite(.serialized, .scratchDirectory, .reportRun)
struct AgentSoakReportTests {
    /// nio sends 10,000 events into 100 rooms while the agent owns the account; every 500 events the account goes to an
    /// app-role host and back (the middle handover with a 5 MB catch-up waiting); then the agent idles 10 minutes.
    @Test
    func agentFootprintAndIdleCpuOverTenThousandEventsReport() async throws {
        let run = try await SystemScenario.with { scenario in
            // Arrange
            let plan = SoakPlan.system(idle: .seconds(600))

            // Act
            return try await AgentSoakReportRun.run(plan, scenario: scenario)
        }

        // Assert
        #expect(run.footprints.count == SoakPlan.system(idle: .seconds(600)).handovers)
        try ReportRun.record(
            try ReportFigure(scenario: "agent.soakFootprint", unit: .bytes, samples: run.footprints, target: FigureTarget(.p99, limit: 40 * 1_024 * 1_024)))
        try ReportRun.record(
            try ReportFigure(scenario: "agent.idleCpu", unit: .partsPerMillion, samples: [run.idleCpuPartsPerMillion], target: FigureTarget(.median, limit: 1_000)))
    }
}

/// PN-S28's schedule against an agent-role `FabricHost`, reading only what the report needs: each batch placed, the
/// host's footprint read from its own `footprint` line, a handover to an app-role host and back (the middle one with
/// the catch-up), then a last batch and, once its notifications are posted, the idle window measured by `ps` and the
/// proxy's log (`IdleMeasurement`).
enum AgentSoakReportRun {
    /// Runs `plan` in `scenario`.
    static func run(_ plan: SoakPlan, scenario: SystemScenario) async throws -> AgentSoakReport {
        let agent = try await scenario.launch(.agent)
        let account = try await scenario.signIn("soak", through: agent)
        let first = try await agent.waitForOwning(account.key)
        return try await SoakTraffic.with(plan, scenario: scenario, user: account.user) { traffic in
            var footprints: [Int64] = []
            var generation = first
            for handover in 0..<plan.handovers {
                let newest = try await traffic.send(perRoom: plan.perRoomPerHandover, label: "batch \(handover)")
                try await soakWithin("batch \(handover) is placed", .seconds(600)) {
                    try await scenario.waitForPlaced(newest, account: account, through: agent)
                }
                footprints.append(try await agent.footprintReading().bytes)
                let app = try await scenario.launch(.app)
                _ = try await app.waitForOwning(account.key)
                if handover == plan.catchUpHandover {
                    try await SoakCatchUp.handBack(from: app, traffic: traffic, plan: plan, scenario: scenario)
                } else {
                    try await app.quit()
                }
                generation = try await agent.waitForOwning(account.key, after: generation)
            }
            let settle = try await traffic.send(perRoom: 1, label: "settle")
            try await soakWithin("the settle batch is placed", .seconds(600)) {
                try await scenario.waitForPlaced(settle, account: account, through: agent)
            }
            let texts = traffic.rooms.indices.map { "settle room \($0) message 0" }
            try await soakWithin("the settle batch's notifications are posted", .seconds(120)) {
                try await CenterRecords(file: scenario.center).waitForEvents(texts, postedBy: agent)
            }
            let idle = try await IdleMeasurement.measure(agent.pid, proxy: scenario.proxy, for: plan.idle)
            return AgentSoakReport(footprints: footprints, idleCpuPartsPerMillion: Int64(idle.cpuShare * 1_000_000))
        }
    }
}

/// What the soak reports.
struct AgentSoakReport: Sendable {
    /// The agent's footprint after each batch, in bytes.
    let footprints: [Int64]
    /// Its CPU share over the idle window, in parts per million.
    let idleCpuPartsPerMillion: Int64
}

// MARK: Soak support (the soak report suites only: real time passes here, as docs/TESTING.md rule 4 allows a report)

/// The scale of one run of PN-S28 (PN 4.2): how many events nio sends, into how many rooms, with how many handovers to
/// an app-role host and back, how large the agent's one big catch-up is, and how long the idle window lasts.
struct SoakPlan: Sendable {
    /// Events nio sends in all.
    let events: Int
    /// Rooms the events are spread over.
    let rooms: Int
    /// Handovers to an app-role host and back, one per `events / handovers` events.
    let handovers: Int
    /// State events of 10,000 bytes the big catch-up carries (5,000 for PN's 50 MB).
    let catchUpStateEvents: Int
    /// The idle window over which the agent's CPU and requests are measured (PN 1.15: 10 minutes).
    let idle: Duration

    /// PN-S28 at its full scale, or at `events` for a trial run: one handover per 5,000 events, 1,000 rooms (fewer for a
    /// trial run, one per 1,000 events), a 50 MB catch-up and a 10-minute idle window.
    static func full(events: Int) -> SoakPlan {
        SoakPlan(
            events: events, rooms: min(1_000, max(events / 1_000, 1)), handovers: max(events / 5_000, 1), catchUpStateEvents: 5_000,
            idle: .seconds(600))
    }

    /// The 10,000-event variant of the `system` suite: the full run's ratios (one handover per 500 events here, so the
    /// teardown check still runs twenty times), a 5 MB catch-up (above the 4 MiB spill threshold, so the agent still
    /// parses it as a spilled stream) and an idle window of `idle`.
    static func system(idle: Duration) -> SoakPlan {
        SoakPlan(events: 10_000, rooms: 100, handovers: 20, catchUpStateEvents: 500, idle: idle)
    }

    /// Messages per room in each handover's batch.
    var perRoomPerHandover: Int {
        max(events / handovers / rooms, 1)
    }

    /// The handover whose catch-up is the big one: the middle one.
    var catchUpHandover: Int {
        handovers / 2
    }
}

/// The soak's traffic: a nio peer (`Tests/Peers/soak`) that created the rooms with the account's user invited and
/// joined, and sends each batch through nio's own `room_send`, many messages per command line.
struct SoakTraffic: Sendable {
    /// The nio peer.
    let peer: NioPeer
    /// The rooms.
    let rooms: [RoomId]

    /// Runs `body` with a peer that created `plan.rooms` rooms and joined `user` to each; stops the peer afterwards.
    static func with<Result: Sendable>(
        _ plan: SoakPlan, scenario: SystemScenario, user: TestAccount, _ body: @Sendable (SoakTraffic) async throws -> Result
    ) async throws -> Result {
        let sender = try await scenario.instance.registerUser(prefix: "soak-sender")
        let extensions = HarnessEnvironment.current.peersDirectory.appending(path: "soak", directoryHint: .isDirectory)
        let peer = try await NioPeer.start(account: sender, homeserver: scenario.instance.baseURL, extensions: [extensions])
        let outcome: Swift.Result<Result, any Error>
        do {
            var rooms: [RoomId] = []
            for index in 0..<plan.rooms {
                let room = try await peer.createRoom(name: "soak \(index)", invite: [user.userID])
                try await scenario.join(room, user: user)
                rooms.append(room)
            }
            outcome = .success(try await body(SoakTraffic(peer: peer, rooms: rooms)))
        } catch {
            outcome = .failure(error)
        }
        await peer.stop()
        return try outcome.get()
    }

    /// Sends `perRoom` messages labelled `label` to every room; returns the newest event of each room.
    func send(perRoom: Int, label: String) async throws -> [EventId] {
        let result = try await peer.peer.send(
            "ext_soak_send",
            [
                "rooms": .array(rooms.map { .string($0.rawValue) }), "per_room": .number(JSONNumber(Int64(perRoom))), "label": .string(label),
                "width": 8,
            ])
        return try result.member("newest").members().map { member in try member.value.decode(EventId.self) }
    }

    /// Grows the first room's state by `count` state events of 10,000 bytes, sent by nio's user (the room's creator).
    func fillState(count: Int, scenario: SystemScenario) async throws {
        guard let room = rooms.first else {
            return
        }
        try await scenario.fillState(of: room, by: peer.account, count: count, size: 10_000)
    }
}

/// The agent's one big catch-up of PN-S28: while an app-role host owns the account, its long polls are held at the
/// proxy, the state is grown, and the app quits (its yield cancels the held request, which has no response byte), so
/// the whole growth reaches the agent in the first `/sync` after it owns the account again.
enum SoakCatchUp {
    /// The name of the proxy hold.
    static let hold = "soak-catch-up"

    /// Grows the state while `app` owns the account and quits `app`; the agent's next `/sync` carries the growth.
    static func handBack(from app: SystemHost, traffic: SoakTraffic, plan: SoakPlan, scenario: SystemScenario) async throws {
        let rule = try await scenario.proxy.addRule(SystemSync.longPoll, .hold(name: hold, until: .release))
        try await soakWithin("the app's long poll is held", .seconds(90)) {
            try await scenario.proxy.awaitPending(.holdsNamed(hold), .atLeast(1))
        }
        try await traffic.fillState(count: plan.catchUpStateEvents, scenario: scenario)
        try await app.quit()
        try await scenario.proxy.removeRule(rule)
        _ = try await scenario.proxy.release(name: hold)
    }
}

/// What the agent spent over an idle window (PN 1.15): CPU time and the requests it made through the proxy.
///
/// PN 1.15 allows an idle agent owning one account one long poll per 30 s poll period and nothing else. tuwunel answers
/// the long poll after a timed-out one at once, because it re-sends the user's own presence although the live filter
/// asks for no presence (observed against tuwunel: each timed-out poll is followed by an answer of about 200 bytes more
/// within milliseconds); that answer is the server's doing, not a wakeup of the agent. So the window's requests are
/// told apart: every one must be a `/sync` long poll (marked at the proxy by a zero delay on `timeout=30000`), the
/// polls the server held for their whole timeout must number at most one per poll period, and the polls it answered
/// early at most one per held poll.
struct IdleMeasurement: Sendable {
    /// The window's length.
    let window: Duration
    /// CPU time (user and system) the agent used in the window.
    let cpu: Duration
    /// Every request the agent started in the window.
    let requests: [IdleRequest]

    /// Measures process `pid` over `window`, during which it is the only client of `proxy` (every host but the agent
    /// quit, and nio and the test go to tuwunel directly), reading the proxy's log every second to time each request.
    static func measure(_ pid: Int32, proxy: FaultProxy, for window: Duration) async throws -> IdleMeasurement {
        let marker = try await proxy.addRule(SystemSync.longPoll, .delay(.zero, at: .request))
        let mark = try await proxy.logMark()
        let before = try ProcessCPU.time(of: pid)
        let clock = ContinuousClock()
        let start = clock.now
        var timings = RequestTimings()
        while start.duration(to: clock.now) < window {
            timings.observe(try await proxy.log(since: mark), at: start.duration(to: clock.now))
            try await Task.sleep(for: .seconds(1))
        }
        let after = try ProcessCPU.time(of: pid)
        timings.observe(try await proxy.log(since: mark), at: start.duration(to: clock.now))
        try await proxy.removeRule(marker)
        return IdleMeasurement(window: window, cpu: after - before, requests: timings.requests)
    }

    /// The agent's CPU share of the window.
    var cpuShare: Double {
        cpu / window
    }

    /// The paths of the requests that were not `/sync` long polls.
    var others: [String] {
        requests.filter { !$0.isLongPoll }.map(\.path)
    }

    /// The long polls the server held for their whole timeout (or still held at the window's end).
    var heldPolls: Int {
        requests.filter { $0.isLongPoll && $0.answer == .held }.count
    }

    /// The long polls the server answered early.
    var earlyPolls: Int {
        requests.filter { $0.isLongPoll && $0.answer == .early }.count
    }

    /// The most held long polls PN 1.15 allows an agent owning one account over the window: one per 30 s poll period,
    /// plus the one in flight at each end.
    var allowedHeldPolls: Int {
        Int(window / RequestTimingBudget.pollPeriod) + 2
    }
}

/// One request an idle agent made.
struct IdleRequest: Sendable, Equatable {
    /// The request path.
    let path: String
    /// Whether it is a `/sync` long poll (`timeout=30000`).
    let isLongPoll: Bool
    /// How the server answered it.
    let answer: PollAnswer
}

/// How the server answered a request of the idle window.
enum PollAnswer: Sendable, Equatable {
    /// After (nearly) its whole timeout, or not yet.
    case held
    /// Well before its timeout.
    case early
}

/// The first and last sightings of each request in the proxy's log, a second apart at most.
struct RequestTimings: Sendable {
    /// When each entry was first seen, by log index.
    private var firstSeen: [Int: Duration] = [:]
    /// When each entry was first seen finished, by log index.
    private var finishedAt: [Int: Duration] = [:]
    /// The latest entries.
    private var entries: [Int: ProxyLogEntry] = [:]

    /// Notes `log`, read `at` into the window.
    mutating func observe(_ log: [ProxyLogEntry], at reading: Duration) {
        for entry in log {
            entries[entry.index] = entry
            if firstSeen[entry.index] == nil {
                firstSeen[entry.index] = reading
            }
            if entry.progress == .finished, finishedAt[entry.index] == nil {
                finishedAt[entry.index] = reading
            }
        }
    }

    /// The requests in log order; a request answered within 25 s of its first sighting was answered early.
    var requests: [IdleRequest] {
        entries.keys.sorted().compactMap { index in
            guard let entry = entries[index], let seen = firstSeen[index] else {
                return nil
            }
            let answer: PollAnswer =
                switch finishedAt[index] {
                case .some(let finished) where finished - seen < .seconds(25): .early
                case .some, .none: .held
                }
            return IdleRequest(path: entry.path, isLongPoll: entry.path == SystemSync.path && entry.faults.contains("delay"), answer: answer)
        }
    }
}

/// The poll period of PN 1.15's idle-wakeup budget.
enum RequestTimingBudget {
    /// The long poll's server timeout (`RequestPlanner.pollTimeout`).
    static let pollPeriod = Duration.seconds(30)
}

/// A process's CPU time read with `ps -o cputime=` (user plus system, `[hh:]mm:ss.cc`), which reads the kernel's
/// accounting without attaching to the process.
enum ProcessCPU {
    /// The CPU time `pid` has used so far.
    static func time(of pid: Int32) throws -> Duration {
        let outcome = try ToolRun.run("/bin/ps", ["-o", "cputime=", "-p", String(pid)])
        let text = outcome.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = text.split(separator: ":")
        guard outcome.status == 0, (2...3).contains(parts.count), let seconds = Double(parts[parts.count - 1]) else {
            throw AgentRigError.tool("ps reported no CPU time for \(pid): \(outcome.standardOutput)")
        }
        let minutes = parts.dropLast().reduce(0) { total, part in total * 60 + (Int(part) ?? 0) }
        return .seconds(minutes * 60) + .milliseconds(Int64((seconds * 1_000).rounded()))
    }
}

/// The faults the bundled agent logs when its safety pass finds owner components that outlived their lease
/// (`LeaseCensus.audit`), streamed by `/usr/bin/log stream` for as long as the capture runs.
final class LeaseFaultCapture: Sendable {
    /// The `log stream` process.
    private let process: ManagedProcess

    /// Starts streaming the census faults of every `Fabric` process, logging into `folder`.
    static func start(folder: URL) async throws -> LeaseFaultCapture {
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "lease-faults", executable: URL(filePath: "/usr/bin/log"),
                arguments: [
                    "stream", "--level", "default", "--style", "ndjson", "--predicate",
                    "process == \"Fabric\" AND eventMessage CONTAINS \"outlived their lease\"",
                ],
                logFile: folder.appending(path: "lease-faults.log", directoryHint: .notDirectory), input: .lifeline, output: .lines))
        try await soakWithin("log stream starts", .seconds(30)) {
            guard case .found = await process.output.firstLine(where: { _ in true }) else {
                throw AgentRigError.tool("log stream ended before it streamed its first line")
            }
        }
        return LeaseFaultCapture(process: process)
    }

    /// A capture over a started process.
    private init(process: ManagedProcess) {
        self.process = process
    }

    /// The census faults so far: each one's message.
    var faults: [String] {
        process.output.lines.compactMap { line in
            guard let document = try? JSONDocument.parse(Array(line.utf8)), let message = try? document.root.decode(String.self, at: "eventMessage"),
                message.contains("outlived their lease")
            else {
                return nil
            }
            return message
        }
    }

    /// Ends the stream.
    func stop() async {
        process.closeInput()
        _ = await process.exited()
    }
}

/// Runs `wait` and returns its value, failing with `HarnessFailure.timedOut` naming `what` once `limit` has passed on
/// the continuous clock, whether or not `wait` has ended: the hang guard of the soak's event waits. The release report
/// runs its suites outside the runner's no-progress watchdog (`scripts/test.sh report`) and without a time limit, so a
/// wait with no deadline (a batch the agent never places while it keeps answering its long polls) would hang the run
/// instead of failing it. `wait` runs in a task of its own that this never awaits: a task group would await a child that
/// ignores cancellation past the deadline. At the deadline, or when the waiting task is cancelled, that task is
/// cancelled and left to end on its own. The helper is this report file's own (private), so no test that gates can
/// bound a wait with it.
@discardableResult
private func soakWithin<Value: Sendable>(
    _ what: String, _ limit: Duration, _ wait: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    /* The first settlement wins: a later one finds the one-element buffer full and is dropped. */
    let (settlements, settle) = AsyncStream.makeStream(of: SoakSettlement<Value>.self, bufferingPolicy: .bufferingOldest(1))
    let work = Task {
        do {
            settle.yield(.ended(.success(try await wait())))
        } catch {
            settle.yield(.ended(.failure(error)))
        }
    }
    let timer = Task {
        do {
            try await ContinuousClock().sleep(for: limit)
        } catch {
            /* sleep only throws CancellationError: the wait settled before its deadline */
            return
        }
        settle.yield(.passed)
    }
    defer {
        work.cancel()
        timer.cancel()
        settle.finish()
    }
    var next = settlements.makeAsyncIterator()
    switch await next.next() {
    case .ended(let outcome):
        return try outcome.get()
    case .passed:
        throw HarnessFailure.timedOut(what: what)
    case nil:
        /* The stream ends unsettled only when the waiting task is cancelled. */
        throw HarnessFailure.timedOut(what: "\(what) (cancelled)")
    }
}

/// How a bounded soak wait settled, whichever came first.
private enum SoakSettlement<Value: Sendable>: Sendable {
    /// The wait ended with this outcome.
    case ended(Result<Value, any Error>)
    /// The deadline passed first.
    case passed
}
