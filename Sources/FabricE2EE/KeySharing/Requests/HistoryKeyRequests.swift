package import FabricCore
package import FabricStore
package import FabricWork
internal import os
internal import Synchronization

/// The bound on asking for the keys of history fetched for search (`docs/research/search-coverage.md` 2.3; the lead's
/// decision of 2026-11-17: ten a minute, newest first). A message of a history page (`CommitOrigin.pagination(_,
/// .searchBackfill)`) whose key the backup or the account's other devices could bring does not ask at once, as a
/// message of the live timeline or of a scroll does: its session is queued (`job_mark` of `HistoryKeyRequestJob`, at
/// minus the message's time, so the newest is asked first), and the job asks for at most `perMinute` sessions a minute.
///
/// A queued session reads as being asked for (`KeyRequestStore.asking`), so its messages say "Waiting for this
/// message…", as one whose first request is under way does, and never "Unable to decrypt" while the request merely
/// waits its turn here (EI 1.20, DESIGN 3.8.3). When the job takes the session it decrypts the session's waiting
/// messages again in its own transaction, where the usual path runs (the backup's on-demand fetch, else one request to
/// the account's other devices), and from then on those messages show exactly what any other message shows: waiting
/// through the first request's answer window, then "Unable to decrypt" with its reason, with the later asks going on
/// silently (`KeyRequestRetries`). Only a session that the usual path would ask for is queued: where neither the backup
/// nor another device can bring the key, the message says why at once, as before.
///
/// ```swift
/// if HistoryKeyRequests.isHistoryPage(txn.origin) { try HistoryKeyRequests.queue(session, sentAt: ts, in: &txn) }
/// ```
package enum HistoryKeyRequests {
    /// Whether `origin` stores a page of history fetched for search.
    package static func isHistoryPage(_ origin: CommitOrigin) -> Bool {
        if case .pagination(_, .searchBackfill) = origin {
            return true
        }
        return false
    }

    /// Queues `session` for the job, the newest message of the session first.
    static func queue(_ session: MegolmSessionId, sentAt instant: ServerInstant, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: HistoryKeyRequestJob.name, item: item(of: session), priority: MarkPriority(0 &- instant.milliseconds), in: &txn)
    }

    /// The mark item of `session`: its ID's UTF-8 bytes.
    static func item(of session: MegolmSessionId) -> [UInt8] {
        Array(session.rawValue.utf8)
    }

    /// Whether `event`'s session waits in the queue (a snapshot's view).
    static func queued(_ event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try !snapshot.query(QueuedQuery.byEvent, event).isEmpty
    }

    /// Whether `event`'s session waits in the queue (a transaction's view).
    static func queued(_ event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try !txn.query(QueuedQuery.byEvent, event).isEmpty
    }
}

/// `e2ee.historyKeyRequests`: asks for the queued sessions of fetched history, at most `perMinute` a minute, newest
/// first (`HistoryKeyRequests`).
///
/// A chunk takes as many marks as the minute still allows and, for each, decrypts the session's waiting messages
/// again (at most `eventsPerSession`), which opens the backup fetch or the request as the usual path does; the starts
/// are counted after the chunk committed. With the minute's allowance spent, or no mark left, the job is drained: it
/// holds no timer, and the drain asks again at the next commit. The allowance is this process's: a relaunch starts a
/// new minute, never more than `perMinute` within one.
///
/// ```swift
/// try jobs.register(HistoryKeyRequestJob(decryption: ingest.decryption, time: lease.time))
/// ```
package struct HistoryKeyRequestJob: DeferredJob {
    /// The marks of one chunk.
    package typealias Plan = [[UInt8]]
    /// The same marks.
    package typealias Output = [[UInt8]]

    /// `e2ee.historyKeyRequests`.
    package static let name = JobName("e2ee.historyKeyRequests")
    /// Either owner, as key requests are.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Background maintenance.
    package static let priority = JobPriority.normal
    /// Sessions asked for per minute at most (the lead's decision of 2026-11-17).
    package static let perMinute = 10
    /// Waiting messages decrypted again per session at most.
    static let eventsPerSession: Int64 = 100

    /// The decryption service whose usual path asks.
    private let decryption: DecryptionService
    /// The awake clock of the minute.
    private let clock: OpenedClock
    /// When this process's last asks started.
    private let starts = AskStarts()

    /// A job asking through `decryption`'s usual path on `time`'s clock.
    package init(decryption: DecryptionService, time: TimeSource) {
        self.decryption = decryption
        clock = OpenedClock.continuous(of: time)
    }

    /// The next marks, as many as the minute still allows; drained when none is left or the minute is spent.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<[[UInt8]]> {
        let allowed = Self.perMinute - starts.count(since: clock.elapsed() - .seconds(60))
        guard allowed > 0 else {
            return .drained
        }
        let marks = try JobMarks.next(job: Self.name, limit: allowed, in: snapshot)
        return marks.isEmpty ? .drained : .chunk(marks.map(\.item))
    }

    /// Nothing off the transaction.
    package func compute(_ plan: [[UInt8]]) async throws(JobFailure) -> [[UInt8]] {
        plan
    }

    /// Removes each mark and decrypts its session's waiting messages again, which asks as the usual path does.
    package func commit(_ output: [[UInt8]], in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        for item in output {
            try JobMarks.remove(job: Self.name, item: item, in: &txn)
            let session = String(decoding: item, as: UTF8.self)
            let events = try txn.query(WaitingOfSession.read, Parameters(session, Self.eventsPerSession))
            guard !events.isEmpty else {
                continue
            }
            for stored in try decryption.sources.events.encryptedEvents(events, in: txn) {
                _ = try decryption.decrypt(stored.event, in: stored.room, prepared: nil, txn: &txn)
            }
        }
        Log.crypto.info("history key requests: \(output.count, privacy: .public) sessions asked for")
        return .progressed(processed: output.count)
    }

    /// Counts the chunk's asks once its transaction committed.
    package func committed(_ output: [[UInt8]]) {
        starts.add(output.count, at: clock.elapsed())
    }
}

/// The start times of this process's asks, for the minute's allowance.
final class AskStarts: Sendable {
    /// The times, oldest first.
    private let times = Mutex<[Duration]>([])

    /// None yet.
    init() {}

    /// Records `count` asks at `now`.
    func add(_ count: Int, at now: Duration) {
        times.withLock { $0 += Array(repeating: now, count: count) }
    }

    /// The asks after `start`, forgetting older ones.
    func count(since start: Duration) -> Int {
        times.withLock { times in
            times.removeAll { $0 <= start }
            return times.count
        }
    }
}

/// Whether an event's session has a mark of `HistoryKeyRequestJob`.
enum QueuedQuery: StoreQuery {
    /// By event.
    case byEvent

    /// The event.
    typealias Bindings = EventNid
    /// One when queued.
    typealias Row = Int64

    /// The SQL: the session index of `undecryptable`, then the mark's primary key.
    var sql: StaticString {
        """
        SELECT 1 FROM undecryptable AS u
        JOIN job_mark AS m ON m.job = 'e2ee.historyKeyRequests' AND m.item = CAST(u.session_id AS BLOB)
        WHERE u.event_nid = ? AND u.session_id IS NOT NULL
        """
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
    /// Read with every undecryptable row the window shows.
    var heat: StatementHeat { .hot }
}

/// The undecryptable events of one session, at most `?2`.
enum WaitingOfSession: StoreQuery {
    /// The read.
    case read

    /// The session and the limit.
    typealias Bindings = Parameters<String, Int64>
    /// The event.
    typealias Row = EventNid

    /// The SQL, by `undecryptable_by_session`.
    var sql: StaticString { "SELECT event_nid FROM undecryptable WHERE session_id = ?1 LIMIT ?2" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
