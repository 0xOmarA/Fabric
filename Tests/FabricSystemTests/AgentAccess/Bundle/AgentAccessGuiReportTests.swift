import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// Agent access's figures on the real bundle (agent access 14; owner decision 18, docs/TESTING.md rules 3 and 4;
/// CR-W12-67): AA-B1's bundled-agent leg, the shipped agent launchd started idle for 10 minutes with its listener up and
/// no client, against the same agent with the Settings preference off (the job declares the Mach service either way, as
/// the bundle's own plist does); and AA-B9's `gui` leg, the bundled `fabric-mcp` relaying to the shipped agent: its
/// footprint, its round trip measured whole over 200 requests and the time it takes to exit once stdin ends. The
/// platform leg (`AgentAccessBridgeReportTests`) measures the same bridge against the probe listener, with the 4 MiB
/// read, which the shipped agent serves only to an approved client.
///
/// Every figure goes to the release report beside its target and never fails a run; a run fails only when the agent or
/// the bridge does not do the work (a request answered with another id, the upload unanswered). What gates the same rows
/// is counted in `Counts/` and in `AgentAccessBridgeChecks`. The bundled agent runs on the system clocks, so real time
/// passes here: only `scripts/test.sh report` with `gui --opt-in` runs it, the owner at the Mac, and its waits on the
/// bridge are bounded by this file's own `bridgeWithin`, since a report run has no watchdog.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest, .reportRun)
struct AgentAccessGuiReportTests {
    /// AA-B1's bundled-agent leg (`access.bundled.idle`): the CPU share in parts per million and the footprint after the
    /// window, with the preference on and off, and their difference against the 0.35 MB target.
    @Test func bundledAgentIdleWithAndWithoutAccessReport() async throws {
        // Arrange
        let window: Duration = .seconds(600)

        // Act
        let off = try await BundledIdleRun.measure(.off, window: window)
        let on = try await BundledIdleRun.measure(.on, window: window)

        // Assert
        #expect(on.pid > 0 && off.pid > 0)
        try ReportRun.record(try ReportFigure(scenario: "access.bundled.idle.cpuOff", unit: .partsPerMillion, samples: [off.cpuPartsPerMillion]))
        try ReportRun.record(
            try ReportFigure(
                scenario: "access.bundled.idle.cpu", unit: .partsPerMillion, samples: [on.cpuPartsPerMillion], target: FigureTarget(.median, limit: 1_000)))
        try ReportRun.record(try ReportFigure(scenario: "access.bundled.idle.footprintOff", unit: .bytes, samples: [off.footprint]))
        try ReportRun.record(
            try ReportFigure(
                scenario: "access.bundled.idle.footprintShare", unit: .bytes, samples: [on.footprint - off.footprint],
                target: FigureTarget(.median, limit: 367_002)))
    }

    /// AA-B9's `gui` leg (`access.bridge`): 200 `tools/list` round trips through the bundled bridge to the shipped agent,
    /// each timed from the line written to its answer read (p95 against 2 ms), a 3 MiB `tools/call` relayed and
    /// answered, the bridge's footprint after each (against 6 MB) and the time from stdin's end to its exit (against
    /// 100 ms).
    @Test func bundledBridgeFootprintRoundTripAndExitReport() async throws {
        // Arrange
        let megabyte: Int64 = 1_024 * 1_024

        // Act
        let measured = try await BundledAgentScenario.with(agentAccess: .on) { context in
            _ = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let bridge = try BundledBridge(context.bundle.bridge)
            defer { bridge.stop() }
            _ = try await bridge.answer(to: BridgeLines.list(id: 0))
            var roundTrips: [Duration] = []
            var answeredOwnID = 0
            for id in 1...200 {
                let start = ContinuousClock.now
                let answer = try await bridge.answer(to: BridgeLines.list(id: id))
                roundTrips.append(start.duration(to: ContinuousClock.now))
                if BridgeLines.id(of: answer) == id {
                    answeredOwnID += 1
                }
            }
            let afterTrips = try AgentFootprint.measure(bridge.pid).bytes
            let upload = try await bridge.answer(to: BridgeLines.call(id: 300, payloadBytes: 3 * 1_024 * 1_024))
            let afterUpload = try AgentFootprint.measure(bridge.pid).bytes
            let exit = try await bridge.timeToExitAfterStdinEnds()
            return BridgeFigures(
                roundTrips: roundTrips, answeredOwnID: answeredOwnID, uploadAnswered: BridgeLines.id(of: upload) == 300,
                footprints: [afterTrips, afterUpload], exit: exit)
        }

        // Assert
        #expect(measured.answeredOwnID == 200)
        #expect(measured.uploadAnswered)
        try ReportRun.record(
            try ReportFigure(scenario: "access.bridge.roundTrip", durations: measured.roundTrips, target: FigureTarget(.p95, limit: 2_000_000)))
        try ReportRun.record(
            try ReportFigure(scenario: "access.bridge.footprint", unit: .bytes, samples: measured.footprints, target: FigureTarget(.p99, limit: 6 * megabyte)))
        try ReportRun.record(
            try ReportFigure(scenario: "access.bridge.exitAfterStdinEnd", durations: [measured.exit], target: FigureTarget(.median, limit: 100_000_000)))
    }
}

/// One idle window of the bundled agent (AA-B1's bundled-agent leg).
enum BundledIdleRun {
    /// The bundled agent with the preference `access`, owning its account and caught up, measured over `window` and
    /// read for its footprint at the end.
    static func measure(_ access: AgentAccessPreference, window: Duration) async throws -> BundledIdle {
        try await BundledAgentScenario.with(agentAccess: access) { context in
            try await context.waitUntilCaughtUp()
            let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let idle = try await IdleMeasurement.measure(pid, proxy: context.scenario.proxy, for: window)
            let footprint = try AgentFootprint.measure(pid).bytes
            return BundledIdle(pid: pid, cpuPartsPerMillion: Int64(idle.cpuShare * 1_000_000), footprint: footprint)
        }
    }
}

/// What one idle window of the bundled agent measured.
struct BundledIdle: Sendable {
    /// The agent's pid.
    let pid: Int32
    /// Its CPU share over the window, in parts per million.
    let cpuPartsPerMillion: Int64
    /// Its footprint at the window's end, in bytes.
    let footprint: Int64
}

/// What the bridge's report leg measured.
struct BridgeFigures: Sendable {
    /// Each `tools/list` round trip.
    let roundTrips: [Duration]
    /// How many of them were answered with their own id.
    let answeredOwnID: Int
    /// Whether the 3 MiB call was answered with its id.
    let uploadAnswered: Bool
    /// The bridge's footprint after the round trips and after the upload, in bytes.
    let footprints: [Int64]
    /// From stdin's end to the bridge's exit.
    let exit: Duration
}

/// The JSON-RPC lines the report writes to the bridge, in the 2026-07-28 form (each request carries its revision in
/// `_meta`, so no handshake comes first), and the id of an answer.
enum BridgeLines {
    /// A `tools/list`.
    static func list(id: Int) -> String {
        #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#
    }

    /// A `tools/call` of `list_accounts` with an argument of `payloadBytes` base64 characters, which the agent refuses
    /// (the client is not approved) once the bridge has relayed it whole.
    static func call(id: Int, payloadBytes: Int) -> String {
        let payload = String(repeating: "QUJD", count: payloadBytes / 4)
        return #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"list_accounts","arguments":{"payload":"\#(payload)"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#
    }

    /// The `id` of an answer line, or `nil` when it is no object with an integer id.
    static func id(of answer: Data) -> Int? {
        guard let object = try? JSONSerialization.jsonObject(with: answer) as? [String: Any] else {
            return nil
        }
        return object["id"] as? Int
    }
}

/// The bundled bridge started by the test process as a client app starts it: lines written to its stdin, its stdout
/// cut into lines on a dispatch thread, its exit reported by its termination handler.
final class BundledBridge: Sendable {
    /// The bridge.
    private let process: Process
    /// Its stdin.
    private let input: FileHandle
    /// Its answer lines.
    private let lines = LineFeed()
    /// Its exit, once.
    private let exited: AsyncStream<Void>

    /// Starts `helper` with this process as its parent.
    init(_ helper: URL) throws {
        let process = Process()
        process.executableURL = helper
        process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "FABRIC_SCRATCH_PATH" }
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let (exited, ended) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        process.terminationHandler = { _ in
            ended.yield()
            ended.finish()
        }
        self.process = process
        self.exited = exited
        input = stdin.fileHandleForWriting
        try process.run()
        let reader = stdout.fileHandleForReading
        let lines = lines
        DispatchQueue(label: "app.fabric.tests.bundled-bridge").async {
            var partial = Data()
            while true {
                let data = reader.availableData
                guard !data.isEmpty else {
                    lines.end()
                    return
                }
                for byte in data {
                    if byte == 0x0A {
                        lines.add(partial)
                        partial = Data()
                    } else {
                        partial.append(byte)
                    }
                }
            }
        }
    }

    /// The bridge's pid.
    var pid: Int32 {
        process.processIdentifier
    }

    /// Writes `request` and answers the next line, which is its answer (requests go one at a time).
    func answer(to request: String) async throws -> Data {
        try input.write(contentsOf: Data((request + "\n").utf8))
        let lines = lines
        guard let answer = try await bridgeWithin("the bridge's answer to \(request.prefix(60))", .seconds(30), { await lines.next() }) else {
            throw AgentRigError.tool("the bridge closed its stdout before answering \(request.prefix(60))")
        }
        return answer
    }

    /// Closes stdin and answers the time until the bridge has exited.
    func timeToExitAfterStdinEnds() async throws -> Duration {
        let start = ContinuousClock.now
        try input.close()
        let exited = exited
        try await bridgeWithin("the bridge's exit after stdin's end", .seconds(30)) {
            for await _ in exited {
                return
            }
        }
        return start.duration(to: ContinuousClock.now)
    }

    /// Ends the bridge if it still runs: its stdin's end is what ends it (agent access 3.2), and should it not, its
    /// parent watch ends it with the test process.
    func stop() {
        try? input.close()
    }
}

/// Lines in arrival order for one reader at a time: `next()` takes the oldest, or waits for the next to arrive, or
/// answers `nil` once the stream has ended.
private final class LineFeed: Sendable {
    /// The lines not taken, the waiting reader and whether the stream ended.
    private let state = Mutex(FeedState())

    /// What the feed holds.
    private struct FeedState {
        /// Lines not taken yet.
        var lines: [Data] = []
        /// The reader waiting for a line.
        var waiter: CheckedContinuation<Data?, Never>?
        /// Whether the bridge closed its stdout.
        var ended = false
    }

    /// A line arrived.
    func add(_ line: Data) {
        let waiter = state.withLock { state -> CheckedContinuation<Data?, Never>? in
            guard let waiter = state.waiter else {
                state.lines.append(line)
                return nil
            }
            state.waiter = nil
            return waiter
        }
        waiter?.resume(returning: line)
    }

    /// The stream ended.
    func end() {
        let waiter = state.withLock { state -> CheckedContinuation<Data?, Never>? in
            state.ended = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: nil)
    }

    /// The oldest line not taken, once there is one; `nil` once the stream ended without one.
    func next() async -> Data? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            let ready = state.withLock { state -> Data?? in
                if !state.lines.isEmpty {
                    return .some(state.lines.removeFirst())
                }
                if state.ended {
                    return .some(nil)
                }
                state.waiter = continuation
                return nil
            }
            if let ready {
                continuation.resume(returning: ready)
            }
        }
    }
}

/// Runs `wait` and returns its value, failing with `HarnessFailure.timedOut` naming `what` once `limit` has passed on
/// the continuous clock: the hang guard of this report's waits on the bridge, since `scripts/test.sh report` runs its
/// suites outside the runner's watchdog. `wait` runs in a task of its own that is cancelled and left to end once the
/// deadline passes. The helper is this report file's own (private), so no test that gates can bound a wait with it.
@discardableResult
private func bridgeWithin<Value: Sendable>(_ what: String, _ limit: Duration, _ wait: @escaping @Sendable () async throws -> Value) async throws -> Value {
    /* The first settlement wins: a later one finds the one-element buffer full and is dropped. */
    let (settlements, settle) = AsyncStream.makeStream(of: Result<Value, any Error>?.self, bufferingPolicy: .bufferingOldest(1))
    let work = Task {
        do {
            settle.yield(.success(try await wait()))
        } catch {
            settle.yield(.failure(error))
        }
    }
    let timer = Task {
        do {
            try await ContinuousClock().sleep(for: limit)
        } catch {
            /* sleep only throws CancellationError: the wait settled before its deadline */
            return
        }
        settle.yield(nil)
    }
    defer {
        work.cancel()
        timer.cancel()
        settle.finish()
    }
    var next = settlements.makeAsyncIterator()
    guard case .some(.some(let outcome)) = await next.next() else {
        throw HarnessFailure.timedOut(what: what)
    }
    return try outcome.get()
}
