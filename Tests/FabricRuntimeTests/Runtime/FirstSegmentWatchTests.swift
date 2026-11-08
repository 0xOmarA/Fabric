import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestTime
import Synchronization
import Testing

/// The refresh timer's `firstSegmentCommitted` moments (EI 1.10's quiet moments): `FirstSegmentWatch` announces the
/// first final sync segment of the lease and of every wake, once each, after the wake's `didWake`. It reads the lease's
/// change feed and publishes into the lease's moments, as the owner wires it; the commits are records published on the
/// feed, and every step settles the manual time source, so each reading follows everything the step caused.
struct FirstSegmentWatchTests {
    /// A head segment announces nothing; the lease's first final segment is announced once; a wake is announced and its
    /// first final segment after it once; a final segment that committed after a wake's first and before the next wake
    /// does not count for that next wake, so two wakes in a row are announced and only the final segment after them
    /// follows.
    @Test
    func theFirstFinalSegmentOfTheLeaseAndOfEachWakeIsAnnouncedOnceAfterItsWake() async throws {
        // Arrange
        let time = ManualTimeSource()
        let feed = ChangeFeed()
        let moments = TrackedFanOut<RefreshMoment>(buffering: .bufferingNewest(64))
        let heard = HeardMoments()
        let stream = moments.subscribe()
        let hearing = time.activity.root("test.heard") { await heard.follow(stream) }
        let watch = FirstSegmentWatch(feed: feed, moments: moments)
        let running = time.activity.root("test.firstSegments") { await watch.run() }
        await time.settle()
        let commits = SegmentCommits(feed: feed)
        var readings: [[RefreshMoment]] = []

        // Act
        try commits.publish(.partial(index: 0))
        await time.settle()
        readings.append(heard.all)
        try commits.publish(.final(index: 1))
        await time.settle()
        try commits.publish(.final(index: 0))
        await time.settle()
        readings.append(heard.all)
        watch.woke()
        await time.settle()
        readings.append(heard.all)
        try commits.publish(.final(index: 0))
        await time.settle()
        readings.append(heard.all)
        try commits.publish(.final(index: 0))
        await time.settle()
        watch.woke()
        await time.settle()
        watch.woke()
        await time.settle()
        readings.append(heard.all)
        try commits.publish(.final(index: 0))
        await time.settle()
        readings.append(heard.all)
        running.cancel()
        await running.value
        moments.finish()
        await hearing.value

        // Assert
        #expect(
            readings == [
                [],
                [.firstSegmentCommitted],
                [.firstSegmentCommitted, .didWake],
                [.firstSegmentCommitted, .didWake, .firstSegmentCommitted],
                [.firstSegmentCommitted, .didWake, .firstSegmentCommitted, .didWake, .didWake],
                [.firstSegmentCommitted, .didWake, .firstSegmentCommitted, .didWake, .didWake, .firstSegmentCommitted],
            ])
        #expect(feed.subscriberCount == 0)
    }
}

/// Sync segment commits published on a feed, numbered from 1.
private final class SegmentCommits: Sendable {
    /// The feed.
    private let feed: ChangeFeed
    /// The last commit number.
    private let last = Mutex<Int64>(0)

    /// Commits on `feed`.
    init(feed: ChangeFeed) {
        self.feed = feed
    }

    /// Publishes the commit of one segment of a sync response.
    func publish(_ segment: BatchSegment) throws {
        let number = last.withLock { last -> Int64 in
            last += 1
            return last
        }
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), segment, position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        feed.publish(CommitRecord(commitSeq: try CommitSeq(number), generation: try OwnershipGeneration(1), origin: origin, changes: DirtySet()))
    }
}

/// The moments a subscription heard, in order.
private final class HeardMoments: Sendable {
    /// The moments so far.
    private let state = Mutex<[RefreshMoment]>([])

    /// The moments so far.
    var all: [RefreshMoment] {
        state.withLock { $0 }
    }

    /// Records every moment of `stream` until it ends.
    func follow(_ stream: TrackedStream<RefreshMoment>) async {
        for await moment in stream {
            state.withLock { $0.append(moment) }
        }
    }
}
