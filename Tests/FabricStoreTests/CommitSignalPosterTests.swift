import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The owner's coalesced `storeCommitted` signal (backbone 2.5).
@Suite(.scratchDirectory)
struct CommitSignalPosterTests {
    /// Commits within one window post a single `storeCommitted` signal, and only once the window ends, so a burst never
    /// floods the other process (backbone 2.5).
    @Test func burstOfCommitsInOneWindowPostsOneSignalAfterTheWindow() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let writer = try await fixture.writer(feed: feed)
        let signals = RecordingSignals()
        let clock = GatedClock()
        let poster = CommitSignalPoster(feed: feed, signals: signals, account: fixture.account, clock: clock)
        let posting = Task { await poster.run() }
        defer { posting.cancel() }
        try await Self.waitForSubscriber(feed)
        for index in 0..<25 {
            try await writer.insertProbe(label: "burst \(index)")
        }
        try await clock.waitForSleeper()
        let beforeWindowEnds = signals.posted

        // Act
        clock.openGate()
        try await signals.waitForPosts(1)
        try await Task.sleep(for: .milliseconds(100))

        // Assert
        #expect(beforeWindowEnds == [])
        #expect(signals.posted == [.storeCommitted(fixture.account)])
    }

    /// A bookkeeping commit marks no input kind but still moves the store's version, so it still posts
    /// `storeCommitted`: a process that only reads must learn of every version change.
    @Test func bookkeepingCommitStillSignalsThatTheStoreMoved() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let feed = ChangeFeed()
        let writer = try await fixture.writer(feed: feed)
        let signals = RecordingSignals()
        let clock = GatedClock()
        let posting = Task {
            await CommitSignalPoster(feed: feed, signals: signals, account: fixture.account, clock: clock).run()
        }
        defer { posting.cancel() }
        try await Self.waitForSubscriber(feed)

        // Act
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.execute(ProbeInsert.item, Parameters("!r:example.org", "bookkeeping", Int64(1)), effect: .bookkeeping)
        }
        try await clock.waitForSleeper()
        clock.openGate()
        try await signals.waitForPosts(1)

        // Assert
        #expect(signals.posted == [.storeCommitted(fixture.account)])
    }

    /// Waits until the poster has subscribed to the feed.
    private static func waitForSubscriber(_ feed: ChangeFeed) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while feed.subscriberCount == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Process signals that record what is posted.
final class RecordingSignals: ProcessSignals {
    /// The posted signals.
    private let log = Mutex<[ProcessSignal]>([])

    /// The signals posted so far.
    var posted: [ProcessSignal] { log.withLock { $0 } }

    /// Records the signal.
    func post(_ signal: ProcessSignal) {
        log.withLock { $0.append(signal) }
    }

    /// A stream that finishes at once.
    func incoming() -> AsyncStream<ProcessSignal> {
        AsyncStream { $0.finish() }
    }

    /// Waits until at least `count` signals were posted.
    func waitForPosts(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while posted.count < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// A clock whose sleeps end only when the test opens its gate, so a window's end is chosen by the test.
final class GatedClock: Clock {
    /// Sleeping callers and whether the gate is open.
    private let state = Mutex<GateState>(GateState())

    /// The underlying instants.
    var now: ContinuousClock.Instant { ContinuousClock.now }
    /// The resolution of the underlying clock.
    var minimumResolution: Duration { ContinuousClock().minimumResolution }

    /// Waits until the gate opens (whatever the deadline).
    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
        state.withLock { $0.sleepers += 1 }
        while !state.withLock({ $0.open }) {
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Opens the gate for every current and later sleeper.
    func openGate() {
        state.withLock { $0.open = true }
    }

    /// Waits until a caller sleeps.
    func waitForSleeper() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while state.withLock({ $0.sleepers }) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

/// The gate's state.
private struct GateState {
    /// Calls to `sleep` so far.
    var sleepers = 0
    /// Whether sleeps end.
    var open = false
}
