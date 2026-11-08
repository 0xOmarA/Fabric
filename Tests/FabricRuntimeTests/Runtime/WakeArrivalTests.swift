import FabricAccount
import FabricCore
import FabricNet
@testable import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The order of a wake's first steps (PN 1.3.6; EI 1.10's quiet moments): every owned account arms its wait for the
/// wake's first sync segment before the network control hears the wake and restarts `/sync`, so a catch-up committed at
/// once counts as that segment. The agent's lease over `RuntimeUnit` (a homeserver that never answers, so only the test
/// commits segments) hears the wake through `ProcessRuntime.arrive(_:at:network:)`, the step the runtime takes for every
/// system event before any other, with a network control that commits a final segment the moment it hears the wake.
@Suite(.scratchDirectory)
struct WakeArrivalTests {
    /// The lease's first final segment committed, so the refresh timer heard `firstSegmentCommitted`. At the wake, the
    /// network control's catch-up commits a final segment before any later step of the event runs: the timer hears
    /// `didWake` and then that segment. A wait armed after the network heard the wake would miss the segment, and a
    /// token due after the wake would wait for the next one, up to one long poll.
    @Test
    func aWakeArmsTheFirstSegmentWaitBeforeTheNetworkControlHearsIt() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        await time.settle()
        let lease = try #require(await runtime.coordinator.runtime(of: account.key))
        let owner = await lease.owner
        let heard = HeardMoments()
        let moments = owner.refreshMoments.subscribe()
        let hearing = time.activity.root("test.heard") { await heard.follow(moments) }
        let segments = FinalSegments(feed: owner.feed)
        segments.commit()
        await time.settle()
        let beforeTheWake = heard.all

        // Act
        ProcessRuntime.arrive(.didWake, at: [lease]) { observation in
            if observation == .wake {
                segments.commit()
            }
        }
        await time.settle()
        let afterTheWake = heard.all
        hearing.cancel()
        await hearing.value
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(beforeTheWake == [.firstSegmentCommitted])
        #expect(afterTheWake == [.firstSegmentCommitted, .didWake, .firstSegmentCommitted])
    }
}

/// Commits of a sync response's final segment, published on a lease's feed as its writer publishes them, numbered far
/// above the lease's own commits.
private final class FinalSegments: Sendable {
    /// The feed.
    private let feed: ChangeFeed
    /// The last commit number.
    private let last = Mutex<Int64>(1_000_000)

    /// Commits on `feed`.
    init(feed: ChangeFeed) {
        self.feed = feed
    }

    /// Publishes the commit of one final segment.
    func commit() {
        let number = last.withLock { last -> Int64 in
            last += 1
            return last
        }
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try! SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        feed.publish(CommitRecord(commitSeq: try! CommitSeq(number), generation: try! OwnershipGeneration(1), origin: origin, changes: DirtySet()))
    }
}

/// The refresh moments a subscription heard, in order.
private final class HeardMoments: Sendable {
    /// The moments so far.
    private let state = Mutex<[RefreshMoment]>([])

    /// The moments so far.
    var all: [RefreshMoment] {
        state.withLock { $0 }
    }

    /// Records every moment of `stream` until it ends or the task is cancelled.
    func follow(_ stream: TrackedStream<RefreshMoment>) async {
        for await moment in stream {
            state.withLock { $0.append(moment) }
        }
    }
}
