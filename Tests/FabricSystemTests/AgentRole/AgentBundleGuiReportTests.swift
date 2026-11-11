import FabricCore
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The bundled agent role's figures as release-report figures (PN-P7, BB-A28, PN-S36, DC `agentRunsDataJobInChunksToItsEnd`;
/// backbone 9.1's agent memory row; owner decision 18, docs/TESTING.md rules 3 and 4): the footprint and attributed dirty
/// memory of the headless role idle and after a catch-up, its footprint under traffic and while a data job runs, and the
/// time launchd takes to start the disk build after an update. The readings depend on the allocator and on the machine's
/// load, so they go to the release report (`ReportRun`) beside their targets and never fail a run; what gates the same
/// rows is `AgentBundleGuiTests` (no window, policy `.prohibited`, the censuses and refusals, the data job's end, the new
/// build) and the resource census of S-IDLE-RESIDUE. The bundled agent runs on the system clocks, so real time passes
/// here: only `scripts/test.sh report` with `gui --opt-in` runs it, the owner at the Mac.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest, .reportRun)
struct AgentBundleGuiReportTests {
    /// PN-P7's figures with ES-S6's additions: the agent's footprint idle (target 25 MB) and after a 10,000-event
    /// catch-up (target 40 MB), and the dirty memory of WebRTC and the UI frameworks it maps but never uses (target 3 MB
    /// each time). The run fails only when the agent never mapped WebRTC, so a small attributed figure could not come
    /// from a reading of anything.
    @Test func headlessRoleFootprintReport() async throws {
        // Arrange
        let megabyte: Int64 = 1_024 * 1_024

        // Act
        let measured = try await BundledAgentScenario.with { context in
            try await context.waitUntilCaughtUp()
            let idle = try AgentFootprint.measure(try await context.root.waitForPhase(.running, build: context.bundle.build))
            context.job.stop()
            let creator = try await context.scenario.instance.registerUser(prefix: "catchup")
            let rooms = try await CatchUpRooms.create(10, scenario: context.scenario, creator: creator, user: context.account.user)
            try await CatchUpRooms.send(1_000, to: rooms, scenario: context.scenario, creator: creator)
            try context.job.start()
            let caughtUpPid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            try await context.waitUntilOwning()
            try await context.waitUntilCaughtUp()
            return HeadlessFootprints(idle: idle, afterCatchUp: try AgentFootprint.measure(caughtUpPid))
        }

        // Assert
        #expect(measured.idle.mapsWebRTC)
        try ReportRun.record(
            try ReportFigure(scenario: "agent.headless.idleFootprint", unit: .bytes, samples: [measured.idle.bytes], target: FigureTarget(.median, limit: 25 * megabyte)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.headless.idleAttributedDirty", unit: .bytes, samples: [measured.idle.attributedDirtyBytes],
                target: FigureTarget(.median, limit: 3 * megabyte)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.headless.catchUpFootprint", unit: .bytes, samples: [measured.afterCatchUp.bytes], target: FigureTarget(.median, limit: 40 * megabyte)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "agent.headless.catchUpAttributedDirty", unit: .bytes, samples: [measured.afterCatchUp.attributedDirtyBytes],
                target: FigureTarget(.median, limit: 3 * megabyte)))
    }

    /// BB-A28's footprint figure: the agent's footprint after every tenth of 300 messages a nio peer sends into an
    /// encrypted room, each awaited in the agent's store, against the 40 MB agent row (p99 of the 30 samples).
    @Test func agentFootprintUnderTrafficReport() async throws {
        // Arrange
        let megabyte: Int64 = 1_024 * 1_024

        // Act
        let samples = try await BundledAgentScenario.with { context in
            let peer = try await context.scenario.peer("traffic")
            let room = try await bundledWithin("the agent's device keys are published and the room is shared", .seconds(120)) {
                try await context.scenario.sharedRoom(context.account, with: peer, encryption: .encrypted)
            }
            let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let before = try context.encryptedEventCount()
            var samples: [Int64] = []
            for index in 1...300 {
                _ = try await peer.sendText("traffic \(index)", to: room)
                try await context.waitUntilStored(encryptedEvents: before + index)
                if index % 10 == 0 {
                    samples.append(try AgentFootprint.measure(pid).bytes)
                }
            }
            return samples
        }

        // Assert
        #expect(samples.count == 30)
        try ReportRun.record(try ReportFigure(scenario: "agent.trafficFootprint", unit: .bytes, samples: samples, target: FigureTarget(.p99, limit: 40 * megabyte)))
    }

    /// DC 2.6 and 5.5's footprint figure (R3-PERFORMANCE-09): the agent's footprint, sampled every half second while it
    /// runs the suite fixture job over a 10,000-event store, against its 40 MB budget (the largest sample). The run fails
    /// only when the job never ends within ten minutes, which `AgentBundleGuiTests` gates without a clock.
    @Test func dataJobFootprintReport() async throws {
        // Arrange
        let megabyte: Int64 = 1_024 * 1_024

        // Act
        let observed = try await BundledAgentScenario.with(environment: ["FABRIC_DATA_JOB": "footprint"]) { context in
            let store = try await DataJobProbe.prepare(context).store
            let pid = try await context.root.waitForPhase(.running, build: context.bundle.build)
            var samples = [try AgentFootprint.measure(pid).bytes]
            let end = ContinuousClock.now + .seconds(600)
            while try DataJobProbe.isRunning(store), ContinuousClock.now < end {
                samples.append(try AgentFootprint.measure(pid).bytes)
                try await Task.sleep(for: .milliseconds(500))
            }
            return DataJobSamples(finished: try !DataJobProbe.isRunning(store), samples: samples)
        }

        // Assert
        #expect(observed.finished)
        try ReportRun.record(
            try ReportFigure(scenario: "agent.dataJobFootprint", unit: .bytes, samples: observed.samples, target: FigureTarget(.p99, limit: 40 * megabyte)))
    }

    /// PN-S36's restart figure (F-PN22, F-PN28): from the new `FabricBuildID` installed in place to launchd's agent of the
    /// disk build reporting `running`, its 10 s throttle included, against 20 s.
    @Test func agentRestartOnUpdateReport() async throws {
        // Arrange
        let bound = Duration.seconds(20)

        // Act
        let elapsed = try await BundledAgentScenario.with(keepAlive: true) { context in
            _ = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let update = try context.bundle.installUpdateInPlace()
            let start = ContinuousClock.now
            _ = try await context.root.waitForPhase(.running, build: update, timeout: .seconds(60))
            return start.duration(to: ContinuousClock.now)
        }

        // Assert
        try ReportRun.record(try ReportFigure(scenario: "agent.restartOnUpdate", durations: [elapsed], target: FigureTarget(.median, limit: Int64(bound / .nanoseconds(1)))))
    }
}

/// What `headlessRoleFootprintReport` measured.
struct HeadlessFootprints: Sendable {
    /// Idle, owning the account.
    let idle: AgentFootprint
    /// After the 10,000-event catch-up.
    let afterCatchUp: AgentFootprint
}

/// What `dataJobFootprintReport` sampled.
struct DataJobSamples: Sendable {
    /// Whether the job's row was gone when sampling ended.
    let finished: Bool
    /// The footprint samples in bytes.
    let samples: [Int64]
}

/// What `footprint -j` reports of one process (backbone 9.1's footprint measure; PN 1.2.5's attributed dirty memory):
/// a reading only report suites take.
struct AgentFootprint: Sendable {
    /// The images whose dirty memory is attributed to WebRTC and the UI frameworks (AppKit excluded: the headless role
    /// uses it), the same set as the wave-0 skeleton measurement (W0-11).
    static let attributedImages = [
        "/WebRTC.framework/", "/SwiftUI.framework/", "/SwiftUICore.framework/", "/AVKit.framework/", "/AVKitCore.framework/",
        "/_AVKit_SwiftUI.framework/", "/QuickLookUI.framework/", "/AVFoundation.framework/", "/CoreImage.framework/", "/ScreenCaptureKit.framework/",
    ]

    /// The physical footprint in bytes.
    let bytes: Int64
    /// Dirty plus compressed bytes of the attributed images.
    let attributedDirtyBytes: Int64
    /// Whether `WebRTC.framework` was mapped at all, so a small attributed figure cannot come from a process that never
    /// loaded it.
    let mapsWebRTC: Bool

    /// Measures `pid`.
    static func measure(_ pid: Int32) throws -> AgentFootprint {
        let report = try TestScratch.newFolder(named: "footprint").appending(path: "footprint.json")
        _ = try ToolRun.require("/usr/bin/footprint", ["-j", report.path(percentEncoded: false), "-v", "-f", "bytes", String(pid)])
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as? [String: Any],
            let process = (object["processes"] as? [[String: Any]])?.first, let footprint = process["footprint"] as? Int64,
            let categories = process["categories"] as? [String: [String: Any]]
        else {
            throw AgentRigError.tool("unexpected footprint report shape")
        }
        var attributed: Int64 = 0
        for (name, values) in categories where attributedImages.contains(where: { name.contains($0) }) {
            guard let dirty = values["dirty"] as? Int64, let swapped = values["swapped"] as? Int64 else {
                throw AgentRigError.tool("footprint category \(name) has no numeric dirty and swapped values")
            }
            attributed += dirty + swapped
        }
        return AgentFootprint(
            bytes: footprint, attributedDirtyBytes: attributed, mapsWebRTC: categories.keys.contains { $0.contains("/WebRTC.framework/") })
    }
}

/// Runs `wait` and returns its value, failing with `HarnessFailure.timedOut` naming `what` once `limit` has passed on
/// the continuous clock, whether or not `wait` has ended: the hang guard of this suite's event waits on tuwunel (the
/// device keys `SystemScenario.sharedRoom` waits for). The release report runs its suites outside the runner's
/// no-progress watchdog (`scripts/test.sh report`) and without a time limit, so a wait with no deadline (an agent that
/// never uploads its keys) would hang the run instead of failing it. `wait` runs in a task of its own that this never
/// awaits: a task group would await a child that ignores cancellation past the deadline. At the deadline, or when the
/// waiting task is cancelled, that task is cancelled and left to end on its own. The helper is this report file's own
/// (private), so no test that gates can bound a wait with it.
@discardableResult
private func bundledWithin<Value: Sendable>(
    _ what: String, _ limit: Duration, _ wait: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    /* The first settlement wins: a later one finds the one-element buffer full and is dropped. */
    let (settlements, settle) = AsyncStream.makeStream(of: BundledSettlement<Value>.self, bufferingPolicy: .bufferingOldest(1))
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

/// How a bounded wait of this suite settled, whichever came first.
private enum BundledSettlement<Value: Sendable>: Sendable {
    /// The wait ended with this outcome.
    case ended(Result<Value, any Error>)
    /// The deadline passed first.
    case passed
}
