import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The production process runtime counts what its owner holds in the environment's census, the one the composition
/// root built (`RuntimeEnvironment.resources`, backbone 6.4, CR-W13-70): the owner's connections, feed subscriptions
/// and lease while it owns, the ledger timer's schedule and clocks, the reconciler's scan, the key import job's meters,
/// the send context, a sync response's to-device portion and the ledger's catch-up ranking; and once the process quit
/// and the lease census audited, every count is back where it was before the process started. The homeserver answers
/// `/sync` only when the test releases it, on a manual clock nothing advances.
@Suite(.scratchDirectory)
struct CompositionCensusTests {
    /// While it owns its account, the app process counts the owner's writer and its four readers in
    /// `sqlite.connections`, their prepared statements, the owner's feed subscriptions and its one lease; after the quit
    /// and the next audit nothing is left.
    @Test func owningProcessCountsItsOwnerInTheEnvironmentCensusUntilItQuits() async throws {
        // Arrange
        let launch = try await CensusLaunch.prepared()
        let before = launch.census.snapshot()

        // Act
        let running = await launch.startOwning()
        let owning = launch.census.snapshot()
        await launch.quit(running)
        let after = launch.census.snapshot()

        // Assert
        #expect(owning[.live(CensusName("sqlite.connections"))] == 1 + RuntimeRole.app.readerCount.value)
        #expect(owning[.live(CensusName("sqlite.statements"))] > 0)
        #expect(owning[.live(CensusName("feed.subscribers"))] > 0)
        #expect(owning[.live(CensusName("leases.tracked"))] == 1)
        #expect(try after.difference(from: before).isEmpty)
    }

    /// The owner's intent engine counts its scheduling snapshots in the environment's census (CR-W13-90): once the
    /// owning process settled after its engine's first reconcile, `work.engineSnapshots` and `work.engineSnapshotRows`
    /// are listed there, a measure that exists only when the composition gave the engine its census, and both read 0
    /// because a reconcile drops its snapshot; after the quit nothing moved.
    @Test func owningProcessCountsItsIntentEngineSnapshotsInTheEnvironmentCensus() async throws {
        // Arrange
        let launch = try await CensusLaunch.prepared()
        let before = launch.census.snapshot()
        let snapshots = CensusMeasure.live(CensusName("work.engineSnapshots"))
        let rows = CensusMeasure.heldBytes(CensusName("work.engineSnapshotRows"))

        // Act
        let running = await launch.startOwning()
        let owning = launch.census.snapshot()
        await launch.quit(running)
        let after = launch.census.snapshot()

        // Assert
        #expect(before.counts[snapshots] == nil)
        #expect(owning.counts[snapshots] == 0)
        #expect(owning.counts[rows] == 0)
        #expect(try after.difference(from: before).isEmpty)
    }

    /// The owner's ledger timer keeps its schedule in the environment's census and sleeps on clocks counted there, and the
    /// reconciler's scan at the owner's start meters its page there: each of these measures exists in the census only
    /// when its choke point was given it. Nothing is scheduled or held once the process settled, and nothing after it quit.
    @Test func ownersLedgerTimerAndReconcilerScanCountInTheEnvironmentCensus() async throws {
        // Arrange
        let launch = try await CensusLaunch.prepared()
        let before = launch.census.snapshot()

        // Act
        let running = await launch.startOwning()
        let owning = launch.census.snapshot()
        await launch.quit(running)
        let after = launch.census.snapshot()

        // Assert
        let measures = Set(owning.counts.keys)
        #expect(measures.isSuperset(of: [
            .live(CensusName("deadlines.ledger")), .live(CensusName("timers.clockSleepers")), .heldBytes(CensusName("notify.liveScanRows")),
        ]))
        #expect(owning[.live(CensusName("deadlines.ledger"))] == 0)
        #expect(owning[.heldBytes(CensusName("notify.liveScanRows"))] == 0)
        #expect(try after.difference(from: before).isEmpty)
    }

    /// The owner's key import job makes its two meters, the export reader's bytes and the sessions held, in the
    /// environment's census when the lease's jobs are registered, and the owner's send context, where decrypt-for-upload
    /// counts its chunks and its open file, is built over that census: a job or a context given another census would leave
    /// the meters out or count its decryptions where nobody reads them. Nothing is held while the process owns, and
    /// nothing is left after it quit.
    @Test func ownersKeyImportAndSendContextCountInTheEnvironmentCensus() async throws {
        // Arrange
        let launch = try await CensusLaunch.prepared()
        let before = launch.census.snapshot()

        // Act
        let running = await launch.startOwning()
        let owning = launch.census.snapshot()
        let sendCensus = await launch.runtime.coordinator.runtime(of: launch.account.key)?.owner.assembly.send.census
        await launch.quit(running)
        let after = launch.census.snapshot()

        // Assert
        #expect(owning.counts[.heldBytes(CensusName("e2ee.keyExportReader"))] == 0)
        #expect(owning.counts[.heldBytes(CensusName("e2ee.importSessions"))] == 0)
        #expect(sendCensus === launch.census)
        #expect(try after.difference(from: before).isEmpty)
    }

    /// A `/sync` response with two to-device events is held as one portion of two events while the owner's sync engine
    /// applies it, metered in the environment's census, and the ledger's catch-up pass over the response ranks in the same
    /// census; once applied, the portion and the ranking hold nothing, and nothing is left after the quit.
    @Test func syncResponseMetersItsToDevicePortionAndRankingInTheEnvironmentCensus() async throws {
        // Arrange
        let launch = try await CensusLaunch.prepared()
        let before = launch.census.snapshot()
        let running = await launch.startOwning()

        // Act
        await launch.answerSync(
            #"{"next_batch":"s1","to_device":{"events":[{"type":"m.dummy","sender":"@bob:fabric.test","content":{}},{"type":"m.dummy","sender":"@bob:fabric.test","content":{}}]},"rooms":{"join":{}}}"#)
        let applied = launch.census.snapshot()
        await launch.quit(running)
        let after = launch.census.snapshot()

        // Assert
        #expect(applied.peak(of: CensusName("sync.toDevicePortions")) == 2)
        #expect(applied[.heldBytes(CensusName("sync.toDevicePortions"))] == 0)
        #expect(applied.counts.keys.contains(.heldBytes(CensusName("notify.rankerViews"))))
        #expect(applied[.heldBytes(CensusName("notify.rankerViews"))] == 0)
        #expect(try after.difference(from: before).isEmpty)
    }
}

/// One app process over a `RuntimeUnit` whose requests go to a `GatedHomeserver`, read through its environment's census.
private struct CensusLaunch {
    /// The clocks and the activity every task of the process runs in.
    let time: ManualTimeSource
    /// The homeserver.
    let server: GatedHomeserver
    /// The unit whose environment the process runs over.
    let unit: RuntimeUnit
    /// The signed-in, initialised account.
    let account: RegisteredAccount
    /// The process runtime.
    let runtime: ProcessRuntime

    /// The census the unit's composition root built.
    var census: ResourceCensus {
        unit.environment.resources
    }

    /// A signed-in account whose store is initialised and a process runtime over it, not running yet.
    static func prepared() async throws -> CensusLaunch {
        let time = ManualTimeSource()
        let server = GatedHomeserver(time: time.timeSource)
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource, sender: server)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        return CensusLaunch(time: time, server: server, unit: unit, account: account, runtime: try unit.processRuntime())
    }

    /// Runs the process until it owns the account and its first `/sync` waits at the homeserver, then lets every task
    /// reach its wait; returns the process's run.
    func startOwning() async -> Task<Void, Never> {
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let runtime = runtime
        let running = time.activity.root("test.process") { await runtime.run() }
        _ = await recorder.waitForOwning()
        await server.requests(atLeast: 1, of: .sync)
        await time.settle()
        return running
    }

    /// Answers the waiting `/sync` with `body` and returns once the engine applied it and asked again, every task at
    /// its wait.
    func answerSync(_ body: String) async {
        let asked = server.count(of: .sync)
        server.releaseSync(body)
        await server.requests(atLeast: asked + 1, of: .sync)
        await time.settle()
    }

    /// Quits the process, waits for its run `running` to end and for its tasks to settle, then audits the lease census,
    /// which drops the ended lease whose components are gone.
    func quit(_ running: Task<Void, Never>) async {
        await runtime.quit(.terminating)
        await running.value
        await time.settle()
        unit.environment.census.audit()
    }
}
