package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// The owner's timer that asks again for device lists whose server failed (EI 1.14, C75; the audit's A-2): without it a
/// user whose server missed one query stayed `failing` until their devices changed or they wrote to this Mac, and every
/// message sent meanwhile reached none of their devices. Each pass reads the failing lists, lets `FailingListPace`
/// decide which are due, and marks those dirty, which starts the one query loop (`DeviceTracker.markDirty`); it wakes
/// at the next one due or when trust changes (a list failing again, answering, or marked dirty by anything else).
///
/// One per member owner, run for the lease (`FailingListRetriesLoop`); a new lease asks every failing list at once.
///
/// ```swift
/// let retries = FailingListRetries(creator: creator, writer: writer, readers: readers, feed: feed, time: time)
/// try await retries.run()
/// ```
package actor FailingListRetries {
    /// The job name of its commits.
    package static let job = JobName("e2ee.failingListRetries")

    /// Marks lists dirty and starts the query loop.
    private let tracker: DeviceTracker
    /// Whether this owner registers the query loop's kind (an owner without it never queries).
    private let queries: Bool
    /// The lease's writer.
    private let writer: FencedWriter
    /// The store's readers.
    private let readers: ReaderPool
    /// The writer's change feed.
    private let feed: ChangeFeed
    /// The clock the pauses run on.
    private let clock: OpenedClock
    /// The instant commits are stamped with.
    private let instants: ContinuousReading
    /// The lease's tracked activity.
    private let activity: Activity
    /// Wakes the loop on a commit of interest.
    private let signal = WakeSignal()
    /// Told the users each pass asks again for (tests).
    private let observer: (@Sendable ([UserId]) -> Void)?
    /// The pace.
    private var pace = FailingListPace()

    /// A timer for the owner whose intents `creator` creates, writing through `writer`, reading through `readers`, woken
    /// by `feed`, on `time`.
    package init(
        creator: IntentCreator, writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, time: TimeSource,
        observer: (@Sendable ([UserId]) -> Void)? = nil
    ) {
        tracker = DeviceTracker(creator: creator)
        queries = creator.registers(QueryKeysKind.self)
        self.writer = writer
        self.readers = readers
        self.feed = feed
        clock = .continuous(of: time)
        instants = ContinuousReading(time.continuous)
        activity = time.activity
        self.observer = observer
    }

    /// Runs until cancelled.
    package func run() async throws(StoreFailure) {
        guard queries else {
            return
        }
        let subscription = feed.subscribe([.trust])
        let end = await withTrackedTaskGroup(in: activity, of: FailingRetriesEnd.self) { group in
            group.addTask("failingListRetries.commits") {
                for await _ in subscription.wakeups {
                    _ = subscription.drain()
                    self.signal.notify()
                }
                return .stopped
            }
            group.addTask("failingListRetries.loop") {
                await self.loop()
            }
            let first = await group.next() ?? .stopped
            group.cancelAll()
            return first
        }
        if case .failed(let failure) = end {
            throw failure
        }
    }

    /// Passes until cancelled, sleeping to the next due list or the next commit of interest.
    private func loop() async -> FailingRetriesEnd {
        while !Task.isCancelled {
            let generation = signal.generation
            let wake: ClockReading?
            do {
                wake = try await look()
            } catch {
                Log.crypto.error("device list retries stopped: \(cases: error)")
                return .failed(error)
            }
            if let wake {
                _ = await clock.wait(until: wake, or: signal, since: generation)
            } else {
                await signal.wait(since: generation)
            }
        }
        return .stopped
    }

    /// One look: marks the due lists dirty; returns when to look next. `run` looks at each wake; a test looks itself, at
    /// the instants it forces on the manual clock.
    package func look() async throws(StoreFailure) -> ClockReading? {
        let failing = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(FailingLists.read, NoBindings()) }.value
        let now = clock.now
        pace.observe(failing, at: now)
        let due = pace.take(at: now)
        if !due.isEmpty {
            let tracker = self.tracker
            let users = due.map(\.user)
            let instant = instants.now
            _ = try await writer.write(.job(Self.job, TraceID.random()), context: CommitContext(attention: .none, now: instant, receivedAt: instant)) {
                txn throws(StoreFailure) in
                _ = try tracker.markDirty(users, in: &txn)
            }
            Log.crypto.info("device lists of \(users.count, privacy: .public) users whose server failed asked again")
            observer?(users)
        }
        return pace.nextLook(at: clock.now)
    }
}

/// How the timer's tasks ended.
private enum FailingRetriesEnd: Sendable {
    /// Cancelled.
    case stopped
    /// The store failed.
    case failed(StoreFailure)
}

/// Reads the tracked users whose last queries failed.
private enum FailingLists: StoreQuery {
    /// Every one.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// One list.
    typealias Row = FailingList

    /// The SQL: `list_state` 4 is `failing`.
    var sql: StaticString {
        """
        SELECT t.user_nid, u.user_id, t.failures FROM tracked_user t JOIN user_ref u ON u.user_nid = t.user_nid
        WHERE t.tracking = 1 AND t.list_state = 4
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
