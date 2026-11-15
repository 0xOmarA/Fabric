package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// The owner's timer that asks the backup again for sessions an on-demand fetch found missing (EI 1.27 "On-demand
/// fetch"), at the pace `BackupFetchPace` sets. A message's decryption starts the first fetch of its session once per
/// backup version (`BackupFetches.ensureOnce`); when the backup held no key then, the device that sent the message may
/// back it up a moment later, so the timer asks again 1, 5 and 30 minutes on, once more at the next lease, and at once
/// when a version read shows the backup's keys changed (`backup_keys_mark`), never more than 20 sessions a minute.
///
/// It reads the waiting sessions after every commit that marks `decryption` or `keyBackup` (a message recorded
/// undecryptable or decrypted, a fetch answered, a version read) and at its own deadlines on the continuous clock, and
/// starts each ask as an `e2ee.backupFetch` in one `.job` transaction. A waiting session is one with a row in
/// `backup_fetch_asked` for the current version and a message still undecryptable for a reason the backup can answer
/// (`keyNotYetReceived`, `sentBeforeThisDevice`, `ratchetedPastIndex`); a message whose backup copy was refused shows
/// `backupCopyUnusable` and is never asked again. Nothing it holds outlives the lease: the next owner starts the pace
/// anew. No version read is added: a changed backup is seen only when a read happens for its own reasons.
///
/// ```swift
/// let retries = BackupFetchRetries(creator: creator, writer: writer, readers: readers, feed: feed, time: time)
/// group.addTask { try await retries.run() }   // cancelled with the lease
/// ```
package actor BackupFetchRetries {
    /// The origin of the timer's transactions.
    package static let job = JobName("e2ee.backupFetchRetries")
    /// The commits after which the waiting sessions are read again.
    private static let interest: Set<InputKind> = [.decryption, .keyBackup]

    /// Starts the fetches.
    private let fetches: BackupFetches
    /// Whether this composition runs fetches at all.
    private let runsFetches: Bool
    /// The owner's writer.
    private let writer: FencedWriter
    /// The owner's readers.
    private let readers: ReaderPool
    /// The writer's change feed.
    private let feed: ChangeFeed
    /// The continuous clock the pace is measured on.
    private let clock: OpenedClock
    /// The same clock as `ContinuousClock` instants: the `now` of the timer's transactions.
    private let instants: ContinuousReading
    /// The activity the timer's tasks are counted in.
    private let activity: Activity
    /// Wakes the loop after a relevant commit.
    private let signal = WakeSignal()
    /// Told of every ask (tests).
    private let observer: (@Sendable ([MegolmSessionId]) -> Void)?
    /// The pace.
    private var pace = BackupFetchPace()

    /// A timer starting fetches through `creator`, committing through `writer`, reading through `readers`, woken by
    /// `feed` and sleeping on `time`'s continuous clock; `observer` is told of each ask's sessions.
    package init(
        creator: IntentCreator, writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, time: TimeSource,
        observer: (@Sendable ([MegolmSessionId]) -> Void)? = nil
    ) {
        fetches = BackupFetches(creator: creator)
        runsFetches = creator.registers(BackupFetchKind.self)
        self.writer = writer
        self.readers = readers
        self.feed = feed
        clock = .continuous(of: time)
        instants = ContinuousReading(time.continuous)
        activity = time.activity
        self.observer = observer
    }

    /// Runs until the calling task is cancelled (the lease ends); throws when the store fails, `fenced` included.
    package func run() async throws(StoreFailure) {
        guard runsFetches else {
            return
        }
        let subscription = feed.subscribe(Self.interest)
        let end = await withTrackedTaskGroup(in: activity, of: RetriesEnd.self) { group in
            group.addTask("backupFetchRetries.commits") {
                for await _ in subscription.wakeups {
                    _ = subscription.drain()
                    self.signal.notify()
                }
                return .stopped
            }
            group.addTask("backupFetchRetries.loop") {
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

    /// Passes and waits until cancelled or the store fails.
    private func loop() async -> RetriesEnd {
        while !Task.isCancelled {
            let generation = signal.generation
            let wake: ClockReading?
            do {
                wake = try await pass()
            } catch {
                Log.backup.error("backup fetch retries stopped: \(cases: error)")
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

    /// Reads the waiting sessions, starts the asks due now and returns when to look again.
    private func pass() async throws(StoreFailure) -> ClockReading? {
        let read = try await readers.read { snapshot throws(StoreFailure) in
            WaitingRead(waiting: try snapshot.query(WaitingFetches.read, NoBindings()), mark: try BackupStateStore.keysMark(in: snapshot))
        }.value
        let now = clock.now
        pace.observe(read.waiting, mark: read.mark, at: now)
        let asks = pace.take(at: now)
        if !asks.isEmpty {
            let fetches = self.fetches
            let instant = instants.now
            _ = try await writer.write(.job(Self.job, TraceID.random()), context: CommitContext(attention: .none, now: instant, receivedAt: instant)) {
                txn throws(StoreFailure) in
                for ask in asks {
                    try fetches.ensure(ask.session, room: ask.room, in: &txn)
                }
            }
            Log.backup.info("backup fetch: \(asks.count, privacy: .public) sessions the backup held no key for asked again")
            observer?(asks.map(\.session))
        }
        return pace.nextLook(at: clock.now)
    }
}

/// How the timer's loop ended.
private enum RetriesEnd: Sendable {
    /// Cancelled.
    case stopped
    /// The store failed.
    case failed(StoreFailure)
}

/// One read of the waiting sessions and the backup's mark.
private struct WaitingRead: Sendable {
    /// The waiting sessions.
    let waiting: [WaitingFetch]
    /// The mark.
    let mark: BackupKeysMark?
}

extension WaitingFetch: SQLRowDecodable {
    /// Decodes `session_id, room_id, priority`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let session = try? MegolmSessionId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        guard let room = try? RoomId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        self.init(session: session, room: room, priority: try row.int64(2))
    }
}

/// The sessions a fetch was started for against the current version whose messages still wait for a reason the backup
/// can answer: 1 `keyNotYetReceived`, 2 `sentBeforeThisDevice`, 7 `ratchetedPastIndex`.
private enum WaitingFetches: StoreQuery {
    /// The read.
    case read

    /// None.
    typealias Bindings = NoBindings
    /// One session.
    typealias Row = WaitingFetch

    /// The SQL; the room is that of its most urgent message.
    var sql: StaticString {
        """
        SELECT a.session_id, r.room_id, min(u.priority)
        FROM backup_fetch_asked AS a
        JOIN backup_state AS s ON s.id = 1 AND s.version = a.version
        JOIN undecryptable AS u ON u.session_id = a.session_id AND u.reason IN (1, 2, 7)
        JOIN room_ref AS r ON r.room_nid = u.room_nid
        GROUP BY a.session_id
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
