import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The change feed and the cross-process watcher (backbone 2.5, 3.5; C14).
@Suite(.scratchDirectory)
struct ChangeFeedTests {
    /// A burst of 300 commits wakes a subscriber, and one drain returns every record in commit order and leaves nothing
    /// for the next, so a slow consumer catches up in one pass instead of once per commit (backbone 2.5).
    @Test func burstOfCommitsIsDrainedAtOnceAfterOneWakeup() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let subscription = feed.subscribe([.timeline])
        let writer = try await fixture.writer(feed: feed)
        for index in 0..<300 {
            try await writer.insertProbe(label: "burst \(index)")
        }
        var wakeups = subscription.wakeups.makeAsyncIterator()

        // Act
        let woke: Void? = await wakeups.next()
        let drained = subscription.drain()
        let second = subscription.drain()

        // Assert
        #expect(woke != nil)
        #expect(drained.map(\.commitSeq.value) == Array(1...300))
        #expect(second == [])
    }

    /// A covered view can miss a wakeup just before hiding. Its single invalidation survives
    /// the handoff, and a commit just after reopening is delivered normally alongside it.
    @Test func aHeldSubscriptionCoalescesOnlyMatchingRecordsAndResumesInOrder() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let subscription = feed.subscribe([.timeline])
        let writer = try await fixture.writer(feed: feed)
        _ = try await writer.insertProbe(label: "unrelated")
        let first = try await writer.insertProbe(label: "changed")

        // Act
        subscription.coalesce { $0.commitSeq.value.isMultiple(of: 2) }
        let atRest = subscription.drain()
        _ = try await writer.insertProbe(label: "unrelated again")
        let ignored = feed.heldRecordCount
        let next = try await writer.insertProbe(label: "next")
        for index in 0..<50 { _ = try await writer.insertProbe(label: "burst \(index)") }
        let pending = feed.heldRecordCount
        subscription.coalesce(whileHidden: nil)
        let visible = try await writer.insertProbe(label: "visible")
        let resumed = subscription.drain()

        // Assert
        #expect(atRest == [first])
        #expect(ignored == 0)
        #expect(pending == 1)
        #expect(resumed == [next, visible])
    }

    /// A subscriber receives only the records whose dirty set meets its interest set.
    @Test func subscriberReceivesOnlyRecordsOfItsInterest() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let timeline = feed.subscribe([.timeline])
        let trust = feed.subscribe([.trust])
        let writer = try await fixture.writer(feed: feed)

        // Act
        let record = try await writer.insertProbe(label: "timeline only")

        // Assert
        #expect(timeline.drain() == [record])
        #expect(trust.drain() == [])
    }

    /// Releasing a subscription removes it from the feed, so a consumer that has gone away keeps no records alive.
    @Test func releasedSubscriptionLeavesTheFeed() {
        // Arrange
        let feed = ChangeFeed()
        var subscription: ChangeSubscription? = feed.subscribe([.summary])
        let before = feed.subscriberCount

        // Act
        subscription = nil

        // Assert
        #expect(before == 1)
        #expect(subscription == nil)
        #expect(feed.subscriberCount == 0)
    }

    /// C14 storage part: a process that only reads sees another writer's commit as a version change and a
    /// coarse record, never as stale data.
    @Test func watcherPublishesACoarseRecordWhenAnotherConnectionCommits() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let readers = try fixture.readers()
        let writer = try await fixture.writer()
        let baseline = try await readers.read { _ in () }.version
        let readerFeed = ChangeFeed()
        let subscription = readerFeed.subscribe([.summary])
        let watcher = CrossProcessCommitWatcher(
            readers: readers, feed: readerFeed, signals: SilentSignals(), account: fixture.account,
            time: ManualTimeSource().timeSource, baseline: baseline)
        let unchanged = try await watcher.check()
        let written = try await writer.insertProbe(label: "from the owner")

        // Act
        let changed = try await watcher.check()

        // Assert
        #expect(unchanged == .unchanged(baseline))
        guard case .published(let record) = changed else {
            Issue.record("no coarse record was published")
            return
        }
        #expect(record.version == written.version)
        #expect(record.origin == .otherProcess)
        #expect(record.changes == .everything)
        #expect(subscription.drain() == [record])
    }

    /// `.otherProcess` names a commit some other process made, so a local write claiming it is refused with a
    /// `storeInvariant` constraint before its body runs: no row is written, `commit_seq` stays put and the feed
    /// publishes nothing.
    @Test func writeClaimingAnotherProcessOriginIsRefusedAndWritesNothing() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let subscription = feed.subscribe([.timeline])
        let writer = try await fixture.writer(feed: feed)
        let readers = try fixture.readers()
        let scope = DirtyScope.room(try RoomId("!probe:example.org"))

        // Act
        let failure = await #expect(throws: StoreFailure.self) {
            try await writer.write(.otherProcess, context: StoreFixture.context) { txn throws(StoreFailure) in
                try txn.execute(
                    ProbeInsert.item, Parameters("!probe:example.org", "claimed", Int64(1)),
                    effect: .changes([.timeline: [scope]]))
            }
        }
        let version = try await readers.read { _ in () }.version

        // Assert
        #expect(
            failure
                == .constraint(
                    ConstraintName(kind: .storeInvariant, detail: "a write cannot have the origin of another process")))
        #expect(try await fixture.labels() == [])
        #expect(version.commitSeq == (try CommitSeq(0)))
        #expect(subscription.drain() == [])
    }

    /// A reader's snapshot carries the store version it reads: generation 1 and commit 0 before any write, then exactly
    /// the version of the latest commit record.
    @Test func readerSnapshotShowsTheVersionOfTheLatestCommit() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let readers = try fixture.readers()
        let writer = try await fixture.writer()
        let first = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeLabels.all, NoBindings()) }

        // Act
        let record = try await writer.insertProbe(label: "new")
        let second = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeLabels.all, NoBindings()) }

        // Assert
        #expect(first.value == [])
        #expect(first.version == StoreVersion(generation: try OwnershipGeneration(1), commitSeq: try CommitSeq(0)))
        #expect(second.value == ["new"])
        #expect(second.version == record.version)
    }
}

/// Process signals that never arrive.
private struct SilentSignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: ProcessSignal) {}

    /// A stream that finishes at once.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}
