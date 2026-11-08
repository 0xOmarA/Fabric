internal import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.redecrypt` (EI 1.20, 1.34; backbone 2.3): drains the sessions a delivering transaction marked because
/// their waiting events did not fit its 200-event budget.
///
/// Each chunk is one transaction that decrypts at most 100 waiting events (well under the 50 ms chunk budget at
/// EI 1.33's 20 ms per 200), in priority order: sessions waiting in the room the app shows
/// (`CommitContext.attention`) first, then marks by their recorded priority (notify candidates before the
/// rest), then age. Every resolved event marks `decryption`, so summaries, counts, the ledger and search update
/// in the chunk that decrypted it. A session's mark goes once no waiting event of it is left beyond the chunk,
/// or when the chunk could read none of its waiting events back. Either owner drains it (`anyOwner`), so a key
/// received by the agent is decrypted by the agent.
///
/// ```swift
/// try jobs.register(RedecryptJob(decryption: ingest.decryption))
/// ```
package struct RedecryptJob: DeferredJob {
    /// `e2ee.redecrypt`.
    package static let name = JobName("e2ee.redecrypt")
    /// The app or the agent.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 2: decrypted content is what the user is waiting to read.
    package static let priority = JobPriority.high
    /// The decryption service.
    private let decryption: DecryptionService
    /// How many waiting events and marked sessions one chunk takes.
    package let limits: RedecryptLimits

    /// A job decrypting with `decryption`, `limits` per chunk (production uses the standard limits).
    package init(decryption: DecryptionService, limits: RedecryptLimits = .standard) {
        self.decryption = decryption
        self.limits = limits
    }

    /// Whether any session is marked.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<Int64> {
        let marked = try RedecryptMarks.count(in: snapshot)
        return marked == 0 ? .drained : .chunk(marked)
    }

    /// Nothing to do off the transaction: decryption needs the transaction's view of the sessions.
    package func compute(_ plan: Int64) async throws(JobFailure) -> Int64 {
        plan
    }

    /// Decrypts the next waiting events and removes the marks of the sessions it finished.
    package func commit(_ output: Int64, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let focused = try focusedSessions(in: txn)
        let next = try RedecryptMarks.next(limit: limits.sessionsPerChunk, in: txn).filter { !focused.contains($0) }
        let sessions = focused + next
        guard !sessions.isEmpty else {
            return .drained
        }
        let run = try decryption.decryptWaiting(of: sessions, budget: limits.eventsPerChunk, in: &txn)
        for session in sessions where run.summary.attempted == 0 || run.leftOver[session] == nil {
            try RedecryptMarks.remove(session, in: &txn)
        }
        Log.crypto.info(
            "re-decryption chunk: \(run.summary.decrypted, privacy: .public) of \(run.summary.attempted, privacy: .public) waiting events decrypted"
        )
        return .progressed(processed: run.summary.attempted)
    }

    /// The marked sessions with waiting events in the rooms the app shows: every timeline the window shows (the
    /// conversation card's, the thread card's and the search preview's, DESIGN.md 3.27.5 over 4.4's H1), the rooms in
    /// the window's order, as intake gives their events `focused` priority (`DecryptionService.priority`), at most a
    /// chunk's sessions in all.
    private func focusedSessions(in txn: borrowing WriteTransaction) throws(StoreFailure) -> [MegolmSessionId] {
        guard case .app(let app) = txn.context.attention else {
            return []
        }
        var rooms: [RoomId] = []
        for timeline in app.shownTimelines where !rooms.contains(timeline.room) {
            rooms.append(timeline.room)
        }
        var sessions: [MegolmSessionId] = []
        for room in rooms {
            let left = limits.sessionsPerChunk - sessions.count
            guard left > 0, case .interned(let nid) = try txn.lookup(room) else {
                continue
            }
            for text in try txn.query(FocusedMarksQuery.byRoom, Parameters(nid, Int64(left))) {
                if let session = try? MegolmSessionId(text), !sessions.contains(session) {
                    sessions.append(session)
                }
            }
        }
        return sessions
    }
}

/// How much one chunk of `e2ee.redecrypt` decrypts (EI 1.20, 1.33): the waiting events decrypted in one transaction
/// and the marked sessions read for them.
package struct RedecryptLimits: Sendable, Equatable {
    /// Waiting events decrypted per chunk.
    package let eventsPerChunk: Int
    /// Marked sessions read per chunk.
    package let sessionsPerChunk: Int

    /// Production: 100 events per chunk (well under the 50 ms chunk budget at EI 1.33's 20 ms per 200) and as many
    /// sessions, so sessions with one waiting event each still fill a chunk.
    package static let standard = RedecryptLimits(eventsPerChunk: 100, sessionsPerChunk: 100)

    /// Limits from their parts; counts below one are raised to one, so every chunk makes progress.
    package init(eventsPerChunk: Int, sessionsPerChunk: Int) {
        self.eventsPerChunk = max(eventsPerChunk, 1)
        self.sessionsPerChunk = max(sessionsPerChunk, 1)
    }
}

/// The marked sessions with waiting events in one room.
private enum FocusedMarksQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room and the limit.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// The session ID.
    typealias Row = String

    /// The SQL; marks are few, and each probes the session index of `undecryptable`.
    var sql: StaticString {
        """
        SELECT m.session_id FROM redecrypt_mark AS m
        WHERE EXISTS (SELECT 1 FROM undecryptable AS u WHERE u.session_id = m.session_id AND u.room_nid = ?1)
        ORDER BY m.priority, m.marked_seq LIMIT ?2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
