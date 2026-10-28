import FabricCore
import FabricStore
import FabricTestStore
import Synchronization
import Testing

/// `CommitWait.until(feed:idle:_:)` (FabricTestStore; docs/TESTING.md 2, CR-W13-28): the read runs again at every commit,
/// once more after the work goes idle, and the wait fails at once when that read still finds no value. The work is a tracked root that changes a
/// recorded state and publishes a commit record for each change, as a writer does; nothing waits on real time.
struct CommitWaitIdleTests {
    /// While the work waits on the outside it is not idle, so only commits can end the wait: the first read finds
    /// nothing and only then answers the work's first outside wait, the work then commits three labels and waits on
    /// the outside again, and the wait returns the value a later read finds after those commits. Each read takes the
    /// labels before it answers the request, so the first one always sees none whenever the work runs.
    @Test func waitReadsAgainAfterCommitsWhenTheFirstReadFindsNothing() async throws {
        // Arrange
        let activity = Activity.tracked()
        let work = CommittingWork()
        let request = Recorder<TrackedResumer<Void, Never>?>(nil)
        let outside = Recorder<TrackedResumer<Void, Never>?>(nil)
        let seen = Recorder<[[String]]>([])
        let root = activity.root("work") {
            await ExternalWait.wait(on: "test.request") { (resumer: TrackedResumer<Void, Never>) in
                request.update { $0 = resumer }
            }
            for label in ["a", "b", "c"] {
                work.commit(label)
            }
            await ExternalWait.wait(on: "test.outside") { (resumer: TrackedResumer<Void, Never>) in
                outside.update { $0 = resumer }
            }
        }
        await activity.quiescent()

        // Act
        let labels = try await CommitWait.until(feed: work.feed, idle: activity) { () async -> [String]? in
            let labels = work.labels
            seen.update { $0.append(labels) }
            _ = request.value?.resume(returning: ())
            return labels.count == 3 ? labels : nil
        }

        // Assert
        #expect(labels == ["a", "b", "c"])
        #expect(seen.value.first == [])
        #expect(seen.value.count >= 2)
        await activity.quiescent()
        _ = outside.value?.resume(returning: ())
        await root.value
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// Work that committed something else and parked at a tracked wait is idle: the wait fails with `idle` instead of
    /// waiting for a commit that will not come.
    @Test func waitFailsAtOnceWhenTheWorkGoesIdleWithoutTheValue() async throws {
        // Arrange
        let activity = Activity.tracked()
        let work = CommittingWork()
        let signal = WakeSignal()
        let root = activity.root("work") {
            work.commit("a")
            await signal.wait(since: 0)
        }

        // Act
        let failure = await #expect(throws: CommitWaitFailure<Never>.self) {
            try await CommitWait.until(feed: work.feed, idle: activity) { () async -> [String]? in
                work.labels.contains("b") ? work.labels : nil
            }
        }

        // Assert
        #expect(failure == .idle)
        #expect(work.labels == ["a"])
        signal.notify()
        await root.value
    }

    /// A value the work committed just before it went idle may reach the store after the read at the start of the wait
    /// and before idleness wins the race with the commit's wakeup: the read after idleness finds it, so the wait
    /// returns it instead of failing with `idle`. The idle source is reached at once and no commit is published, so
    /// the read at the start finds nothing and only the read after idleness can find the value.
    @Test func readAfterIdlenessReturnsTheValueTheFirstReadMissed() async throws {
        // Arrange
        let feed = ChangeFeed()
        let reads = Recorder(0)

        // Act
        let value = try await CommitWait.until(feed: feed, idle: IdleAtOnce()) { () async -> String? in
            reads.update { $0 += 1 }
            return reads.value == 1 ? nil : "committed"
        }

        // Assert
        #expect(value == "committed")
        #expect(reads.value == 2)
    }

    /// A read that fails ends the wait with its failure; the work waits on the outside throughout, so it never goes
    /// idle and the failure comes from the read at the start of the wait.
    @Test func failingReadEndsTheWaitWithItsFailure() async throws {
        // Arrange
        let activity = Activity.tracked()
        let work = CommittingWork()
        let outside = Recorder<TrackedResumer<Void, Never>?>(nil)
        let root = activity.root("work") {
            await ExternalWait.wait(on: "test.outside") { (resumer: TrackedResumer<Void, Never>) in
                outside.update { $0 = resumer }
            }
        }
        await activity.quiescent()

        // Act
        let failure = await #expect(throws: CommitWaitFailure<StoreFailure>.self) {
            try await CommitWait.until(feed: work.feed, idle: activity) { () async throws(StoreFailure) -> [String]? in
                throw .diskFull
            }
        }

        // Assert
        #expect(failure == .read(.diskFull))
        _ = outside.value?.resume(returning: ())
        await root.value
    }
}

/// Labels that tracked work records, publishing one commit record per label to its feed as a writer would.
private final class CommittingWork: Sendable {
    /// The feed the records go to.
    let feed = ChangeFeed()
    /// The labels committed so far.
    private let state = Mutex<[String]>([])

    /// The labels committed so far.
    var labels: [String] {
        state.withLock { $0 }
    }

    /// Records `label` and publishes its commit.
    func commit(_ label: String) {
        let sequence = state.withLock { labels -> Int in
            labels.append(label)
            return labels.count
        }
        if let commitSeq = try? CommitSeq(Int64(sequence)), let generation = try? OwnershipGeneration(1) {
            feed.publish(CommitRecord(commitSeq: commitSeq, generation: generation, origin: .ownership, changes: DirtySet()))
        }
    }
}

/// Work that is idle from the start: the double for a source that reports idleness before any commit's wakeup.
private struct IdleAtOnce: CommitIdleSource {
    /// Reached at once.
    func untilIdle() async -> ActivityWaitEnd {
        .reached
    }
}

/// A value a test's tasks record into.
private final class Recorder<Value: Sendable>: Sendable {
    /// The value.
    private let state: Mutex<Value>

    /// A recorder holding `initial`.
    init(_ initial: Value) {
        state = Mutex(initial)
    }

    /// The value now.
    var value: Value {
        state.withLock { $0 }
    }

    /// Changes the value.
    func update(_ change: (inout Value) -> Void) {
        state.withLock { change(&$0) }
    }
}
