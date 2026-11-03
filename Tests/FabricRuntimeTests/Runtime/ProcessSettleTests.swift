import FabricAccount
import FabricCore
import FabricNotify
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The clock and tracking migration is complete for the production process runtime (backbone 3.7, docs/TESTING.md 2,
/// run-17 C-DONE): for either role, every wait the composition's tasks reach on the way through acquiring an account,
/// applying a `/sync` batch and running the reconciler's passes is a tracked wait or a declared external one, so the
/// manual time source's `settle` and `advance` return after each step with no tracked task running and none miscounted.
/// A full-composition test (FabricHost, the app and agent roles, the UI) drives time only through `advance` and
/// `settle`, which would hang on an untracked wait anywhere on this path.
@Suite(.scratchDirectory)
struct ProcessSettleTests {
    /// The process acquires its signed-in account and its first `/sync` waits at the homeserver; the homeserver answers
    /// it with a batch of two to-device events, the engine asks again and the batch's commit wakes the reconciler, which
    /// coalesces; the clock moves by the coalescing delay and the signalled pass runs, then by the safety interval and
    /// the timed pass runs (the long poll's own deadlines reissue `/sync` on the way), each pass parking the loop for the
    /// next safety interval. After each step the source settled with nothing running, nothing miscounted and the
    /// account's ownership, sync and reconciler loops parked.
    @Test(arguments: [RuntimeRole.app, .agent])
    func processRuntimeSettlesAfterAcquisitionASyncBatchAndItsReconcilerPass(role: RuntimeRole) async throws {
        // Arrange
        let launch = try await SettleLaunch.prepared(role: role)
        let running = await launch.startOwning()
        let acquired = try await launch.reading()

        // Act
        await launch.answerSync(
            #"{"next_batch":"s1","to_device":{"events":[{"type":"m.dummy","sender":"@bob:fabric.test","content":{}},{"type":"m.dummy","sender":"@bob:fabric.test","content":{}}]},"rooms":{"join":{}}}"#)
        let synced = try await launch.reading()
        await launch.time.advance(by: PresentationReconciler.coalescing)
        let signalledPass = try await launch.reading()
        await launch.time.advance(by: PresentationReconciler.safetyInterval)
        let timedPass = try await launch.reading()
        await launch.quit(running)

        // Assert
        let readings = [acquired, synced, signalledPass, timedPass]
        for reading in readings {
            #expect(reading.activity?.running == [])
            #expect(reading.activity?.busy == 0)
            #expect(reading.activity?.imbalances == 0)
            let parked = Set(reading.activity?.parked ?? [])
            #expect(parked.isSuperset(of: Self.ownerLoops))
        }
        #expect(readings.prefix(3).map(\.syncRequests) == [1, 2, 2])
        let settled = ReconcilerSettlement.settled(timedPassIn: PresentationReconciler.safetyInterval)
        #expect(readings.map(\.reconciler) == [settled, .working, settled, settled])
        let snapshots = readings.map(\.reconcilerSnapshots)
        #expect(zip(snapshots.dropFirst(), snapshots).map { $0 - $1 } == [0, 1, 1])
        #expect(launch.time.activity.snapshot?.live == 0)
    }

    /// The labels of the account's loops that park while the process owns it, in either role.
    static let ownerLoops: Set<String> = ["ownership.account", "owner.sync", "owner.reconciler", "loop.sync"]
}

/// One process of a role over a `RuntimeUnit` whose requests go to a `GatedHomeserver`, on one manual time source.
private struct SettleLaunch {
    /// The clocks and the activity every task of the process runs in.
    let time: ManualTimeSource
    /// The homeserver.
    let server: GatedHomeserver
    /// The signed-in, initialised account (the agent owns only an initialised store).
    let account: RegisteredAccount
    /// The process runtime.
    let runtime: ProcessRuntime

    /// A signed-in account whose store is initialised and a process runtime of `role` over it, not running yet.
    static func prepared(role: RuntimeRole) async throws -> SettleLaunch {
        let time = ManualTimeSource()
        let server = GatedHomeserver(time: time.timeSource)
        let unit = try await RuntimeUnit.make(role: role, time: time.timeSource, sender: server)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        return SettleLaunch(time: time, server: server, account: account, runtime: try unit.processRuntime())
    }

    /// Runs the process until it owns the account and its first `/sync` waits at the homeserver, then settles; returns
    /// the process's run.
    func startOwning() async -> Task<Void, Never> {
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let runtime = runtime
        let running = time.activity.root("test.process") { await runtime.run() }
        _ = await recorder.waitForOwning()
        await server.requests(atLeast: 1, of: .sync)
        await time.settle()
        return running
    }

    /// Answers the waiting `/sync` with `body` and settles: the engine's next request is its next wait.
    func answerSync(_ body: String) async {
        server.releaseSync(body)
        await time.settle()
    }

    /// The activity, the `/sync` requests so far and the owner's reconciler, read now.
    func reading() async throws -> SettleReading {
        let owner = try #require(await runtime.coordinator.runtime(of: account.key))
        return SettleReading(
            activity: time.activity.snapshot, syncRequests: server.count(of: .sync),
            reconciler: await owner.reconcilerSettlement(), reconcilerSnapshots: await owner.owner.reconciler.work.snapshots)
    }

    /// Quits the process and waits for its run `running` to end and for its tasks to settle.
    func quit(_ running: Task<Void, Never>) async {
        await runtime.quit(.terminating)
        await running.value
        await time.settle()
    }
}

/// What one step left behind.
private struct SettleReading {
    /// The tracked tasks of the process.
    let activity: ActivitySnapshot?
    /// The `/sync` requests the homeserver received so far.
    let syncRequests: Int
    /// Whether the owner's reconciler has nothing to do until a trigger, and when its timed pass is due.
    let reconciler: ReconcilerSettlement
    /// The store snapshots the owner's reconciler read so far, one or more per pass.
    let reconcilerSnapshots: Int
}
