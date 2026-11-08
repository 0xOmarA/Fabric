import FabricCore
import Testing

/// `ResourceCensus` (backbone 6.4, CR-W13-27): live counters, tokens and held-byte meters give exact counts, snapshots
/// name every measure that moved, the live task count follows the census's `Activity`, and two censuses never see each
/// other's objects. Every check reads counts after the operations returned: no test reads or waits on real time.
struct ResourceCensusTests {
    /// A counter reads opens minus closes, and the difference from an empty census names it with its exact delta.
    @Test func openedAndClosedObjectsLeaveTheExactLiveCount() throws {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let connections = census.counter(CensusName("sqlite.connections"))
        let before = census.snapshot()

        // Act
        for _ in 0..<5 {
            connections.opened()
        }
        connections.closed()
        connections.closed()

        // Assert
        let after = census.snapshot()
        #expect(connections.current == 3)
        #expect(after[.live(CensusName("sqlite.connections"))] == 3)
        #expect(try after.difference(from: before).moves == [
            CensusMove(measure: .live(CensusName("sqlite.connections")), before: 0, after: 3)
        ])
        #expect(connections.imbalances == 0)
    }

    /// A token keeps its object counted while it lives and its deinit takes it out, so releasing every token returns
    /// the census to where it was.
    @Test func aTokenCountsItsObjectUntilItIsReleased() throws {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let files = census.counter(CensusName("files.open"))
        let before = census.snapshot()
        var tokens = (0..<4).map { _ in files.token() }
        let held = census.snapshot()[.live(CensusName("files.open"))]

        // Act
        tokens.removeAll()

        // Assert
        #expect(held == 4)
        #expect(tokens.isEmpty)
        #expect(try census.snapshot().difference(from: before).isEmpty)
        #expect(files.imbalances == 0)
    }

    /// A close with nothing open stays at zero and is recorded as an imbalance, so a double close can never cancel out
    /// an object left open elsewhere.
    @Test func aCloseWithNothingOpenIsAnImbalanceAndNeverANegativeCount() throws {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let statements = census.counter(CensusName("sqlite.statements"))
        statements.opened()
        let before = census.snapshot()

        // Act
        statements.closed()
        statements.closed()
        statements.closed()

        // Assert
        #expect(statements.current == 0)
        #expect(statements.imbalances == 2)
        #expect(try census.snapshot().difference(from: before).moves == [
            CensusMove(measure: .live(CensusName("sqlite.statements")), before: 1, after: 0),
            CensusMove(measure: .liveImbalances(CensusName("sqlite.statements")), before: 0, after: 2),
        ])
    }

    /// A meter reads the bytes held now and the most held at once; a release lowers the first and never the second.
    @Test func heldBytesTrackTheBytesHeldAndTheHighWaterMark() {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let window = census.heldBytes(CensusName("media.window"))

        // Act
        window.hold(10)
        window.hold(20)
        window.release(25)
        window.hold(5)

        // Assert
        #expect(window.reading == HeldReading(current: 10, peak: 30, imbalances: 0))
        let snapshot = census.snapshot()
        #expect(snapshot[.heldBytes(CensusName("media.window"))] == 10)
        #expect(snapshot.peak(of: CensusName("media.window")) == 30)
    }

    /// `resetPeak()` starts a new high-water mark at the bytes held now, so a measured phase after warm-up reads only its
    /// own peak.
    @Test func resetPeakStartsANewHighWaterMarkAtTheBytesHeldNow() {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let window = census.heldBytes(CensusName("keys.importPieces"))
        window.hold(100)
        window.release(94)

        // Act
        window.resetPeak()
        let reset = window.peak
        window.hold(3)

        // Assert
        #expect(reset == 6)
        #expect(window.reading == HeldReading(current: 9, peak: 9, imbalances: 0))
    }

    /// A release of more than is held leaves zero, and negative or overflowing amounts change nothing; each is
    /// recorded as an imbalance and none leaves a negative or wrapped holding.
    @Test func faultyAmountsAreImbalancesThatNeverLeaveANegativeOrWrappedHolding() {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let segment = census.heldBytes(CensusName("sync.segment"))
        let overflow = census.heldBytes(CensusName("sync.overflow"))
        segment.hold(8)
        overflow.hold(Int.max)

        // Act
        segment.hold(-4)
        segment.release(-4)
        segment.release(12)
        overflow.hold(1)

        // Assert
        #expect(segment.reading == HeldReading(current: 0, peak: 8, imbalances: 3))
        #expect(overflow.reading == HeldReading(current: Int.max, peak: Int.max, imbalances: 1))
    }

    /// Two sites naming the same resource share one counter and one meter, so per-account copies of a component add up
    /// in one count.
    @Test func sitesNamingTheSameResourceShareOneCountAndOneMeter() {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let first = census.counter(CensusName("feed.subscribers"))
        let second = census.counter(CensusName("feed.subscribers"))
        let firstMeter = census.heldBytes(CensusName("net.collector"))
        let secondMeter = census.heldBytes(CensusName("net.collector"))

        // Act
        first.opened()
        second.opened()
        firstMeter.hold(7)
        secondMeter.hold(5)

        // Assert
        #expect(first.current == 2)
        #expect(second.current == 2)
        #expect(firstMeter.reading == HeldReading(current: 12, peak: 12, imbalances: 0))
        #expect(census.snapshot()[.live(CensusName("feed.subscribers"))] == 2)
    }

    /// Two censuses with the same names keep their own counts: work counted in one leaves the other's difference empty,
    /// which is what lets parallel in-process tests each read only their own objects.
    @Test func twoCensusesNeverCountEachOthersObjects() throws {
        // Arrange
        let mine = ResourceCensus(activity: .untracked)
        let theirs = ResourceCensus(activity: .untracked)
        let myTimers = mine.counter(CensusName("timers.sleepers"))
        let theirTimers = theirs.counter(CensusName("timers.sleepers"))
        let theirBuffer = theirs.heldBytes(CensusName("media.window"))
        let mineBefore = mine.snapshot()
        let theirsBefore = theirs.snapshot()

        // Act
        myTimers.opened()
        myTimers.opened()
        mine.heldBytes(CensusName("media.window")).hold(64)

        // Assert
        #expect(try theirs.snapshot().difference(from: theirsBefore).isEmpty)
        #expect(theirTimers.current == 0)
        #expect(theirBuffer.reading == HeldReading(current: 0, peak: 0, imbalances: 0))
        #expect(try mine.snapshot().difference(from: mineBefore).moves == [
            CensusMove(measure: .heldBytes(CensusName("media.window")), before: 0, after: 64),
            CensusMove(measure: .live(CensusName("timers.sleepers")), before: 0, after: 2),
        ])
    }

    /// A snapshot of one census cannot be compared with another's, even when both hold the same counts: their counts
    /// are of different objects.
    @Test func snapshotsOfTwoCensusesCannotBeCompared() {
        // Arrange
        let mine = ResourceCensus(activity: .untracked)
        let theirs = ResourceCensus(activity: .untracked)
        let theirSnapshot = theirs.snapshot()

        // Act
        let compared = Result { () throws(CensusError) -> CensusDifference in
            try mine.snapshot().difference(from: theirSnapshot)
        }

        // Assert
        #expect(throws: CensusError.differentCensus) { try compared.get() }
    }

    /// The live task count is the census's tracked activity's: a parked root is live, and once it ends the difference
    /// names the task count's move.
    @Test func liveTasksComeFromTheCensusActivity() async throws {
        // Arrange
        let activity = Activity.tracked()
        let census = ResourceCensus(activity: activity)
        let signal = WakeSignal()
        let root = activity.root("census.loop") { await signal.wait(since: 0) }
        await activity.quiescent()
        let running = census.snapshot()

        // Act
        signal.notify()
        await root.value

        // Assert
        let ended = census.snapshot()
        #expect(running.liveTasks == .counted(1))
        #expect(ended.liveTasks == .counted(0))
        #expect(try ended.difference(from: running).moves == [CensusMove(measure: .liveTasks, before: 1, after: 0)])
    }

    /// A census over an untracked activity, as in production, counts no tasks and still counts its counters.
    @Test func anUntrackedCensusCountsNoTasksButStillCountsItsObjects() {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let roots = census.counter(CensusName("tasks.roleRoots"))

        // Act
        roots.opened()

        // Assert
        let snapshot = census.snapshot()
        #expect(snapshot.liveTasks == .uncounted)
        #expect(snapshot.counts[.liveTasks] == nil)
        #expect(snapshot[.live(CensusName("tasks.roleRoots"))] == 1)
    }

    /// The difference lists only measures that moved, in name order, counts a counter made in between as zero before,
    /// and ignores a peak that rose while the bytes held came back.
    @Test func differenceNamesOnlyMovedMeasuresInOrderAndIgnoresPeaks() throws {
        // Arrange
        let census = ResourceCensus(activity: .untracked)
        let zeta = census.counter(CensusName("zeta.handles"))
        let steady = census.counter(CensusName("beta.steady"))
        let buffer = census.heldBytes(CensusName("gamma.buffer"))
        steady.opened()
        let before = census.snapshot()

        // Act
        zeta.opened()
        census.counter(CensusName("alpha.made")).opened()
        census.counter(CensusName("delta.unused")).opened()
        census.counter(CensusName("delta.unused")).closed()
        buffer.hold(8)
        buffer.release(8)

        // Assert
        let after = census.snapshot()
        #expect(try after.difference(from: before).moves == [
            CensusMove(measure: .live(CensusName("alpha.made")), before: 0, after: 1),
            CensusMove(measure: .live(CensusName("zeta.handles")), before: 0, after: 1),
        ])
        #expect(after.peak(of: CensusName("gamma.buffer")) == 8)
        #expect(before.peak(of: CensusName("gamma.buffer")) == 0)
    }

    /// Opens, closes and token releases from many tasks at once leave the exact count: every update is atomic.
    @Test func concurrentOpensAndClosesLeaveTheExactCount() async {
        // Arrange
        let activity = Activity.tracked()
        let census = ResourceCensus(activity: activity)
        let counter = census.counter(CensusName("net.inFlight"))
        let meter = census.heldBytes(CensusName("net.window"))

        // Act
        await withTrackedDiscardingTaskGroup(in: activity) { group in
            for worker in 0..<16 {
                group.addTask("worker \(worker)") {
                    for _ in 0..<200 {
                        counter.opened()
                        meter.hold(3)
                        _ = counter.token()
                    }
                    for _ in 0..<150 {
                        counter.closed()
                        meter.release(3)
                    }
                }
            }
        }

        // Assert
        #expect(counter.current == 16 * 50)
        #expect(counter.imbalances == 0)
        #expect(meter.current == 16 * 50 * 3)
        #expect(meter.reading.imbalances == 0)
        #expect(census.snapshot().liveTasks == .counted(0))
    }
}
