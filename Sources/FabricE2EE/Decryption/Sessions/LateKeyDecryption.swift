package import FabricCore
internal import FabricCrypto
internal import FabricStore
internal import os

/// Late keys (EI 1.20, Law 4, C87; backbone 2.3, attack R2-PERFORMANCE-11): the waiting events of the sessions a
/// transaction delivered decrypt in that transaction, at most 200 in total across every key it imports, notify
/// candidates first; the sessions whose waiting events did not fit are marked for `e2ee.redecrypt`.
///
/// The lookup is session-indexed (`undecryptable_by_session`), never a scan (C74). An event is taken when its
/// reason waits for a key, or when it is `ratchetedPastIndex` past the held copy's new first index. Each taken
/// event counts against the budget whatever its outcome, and each outcome changes its row so the same event is
/// not taken again for the same copy. A waiting event whose ciphertext DC no longer holds is left alone.
extension DecryptionService {
    /// Decrypts the waiting events of the sessions in `waiting`, most urgent first, within the inline budget, and
    /// marks the sessions with events left over.
    func decryptWaiting(_ waiting: WaitingSessions, in txn: inout WriteTransaction) throws(StoreFailure)
        -> LateKeySummary
    {
        let run = try decryptWaiting(of: waiting.sessions, budget: inlineBudget.inlineEvents, in: &txn)
        for (session, priority) in run.leftOver {
            try RedecryptMarks.mark(session, priority: priority, in: &txn)
        }
        if run.summary.attempted > 0 || !run.leftOver.isEmpty {
            Log.crypto.notice(
                "late keys: \(run.summary.decrypted, privacy: .public) waiting events decrypted, \(run.summary.attempted - run.summary.decrypted, privacy: .public) still undecryptable, \(run.leftOver.count, privacy: .public) sessions deferred"
            )
        }
        let unapplied = try unapplied(of: waiting.sessions, deferred: run.leftOver, in: txn)
        if unapplied > 0 {
            Log.crypto.error("late keys: \(unapplied, privacy: .public) waiting events of sessions whose key arrived were not decrypted")
        }
        return LateKeySummary(
            attempted: run.summary.attempted, decrypted: run.summary.decrypted, deferredSessions: run.leftOver.count, unapplied: unapplied)
    }

    /// The waiting events of `sessions`, whose keys this transaction delivered, that a key now held should have
    /// decrypted and did not: none of a session left to the re-decryption job (`deferred`). Each event the run took
    /// changed its row, so an event still waiting here was not taken (DC no longer holds its message) or its key was not
    /// applied: the check the lead asked for on the owner's report of 2026-11-17, counted at most 100 per session.
    private func unapplied(
        of sessions: [FabricCore.MegolmSessionId], deferred: [FabricCore.MegolmSessionId: RedecryptPriority], in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> Int {
        var count = 0
        for session in sessions where deferred[session] == nil {
            guard let id = CryptoSessionID(session), case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: txn) else {
                continue
            }
            count += try UndecryptableStore.waiting(for: session, heldFrom: stored.state.firstKnownIndex, limit: 100, in: txn).count
        }
        return count
    }

    /// Decrypts up to `budget` waiting events of `sessions`, most urgent first, and reports which sessions still
    /// have waiting events beyond what was taken, with their most urgent priority.
    func decryptWaiting(of sessions: [FabricCore.MegolmSessionId], budget: Int, in txn: inout WriteTransaction) throws(StoreFailure)
        -> WaitingRun
    {
        guard !sessions.isEmpty else {
            return WaitingRun(summary: WaitingRunSummary(), leftOver: [:])
        }
        let interval = Signposts.begin(.cryptoMegolmBatch)
        defer { interval.end() }
        var candidates: [WaitingCandidate] = []
        var beyond: [FabricCore.MegolmSessionId: RedecryptPriority] = [:]
        var held: [FabricCore.MegolmSessionId: StoredInboundSession] = [:]
        for session in sessions {
            guard let id = CryptoSessionID(session), case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: txn)
            else {
                continue
            }
            held[session] = stored
            let rows = try UndecryptableStore.waiting(
                for: session, heldFrom: stored.state.firstKnownIndex, limit: budget + 1, in: txn)
            candidates += rows.prefix(budget).map { WaitingCandidate(session: session, row: $0) }
            if let extra = rows.dropFirst(budget).first {
                beyond[session] = extra.priority
            }
        }
        let ordered = candidates.sorted { ($0.row.priority, $0.row.firstSeq, $0.row.event) < ($1.row.priority, $1.row.firstSeq, $1.row.event) }
        let taken = Array(ordered.prefix(budget))
        for skipped in ordered.dropFirst(budget) {
            beyond[skipped.session] = min(beyond[skipped.session] ?? skipped.row.priority, skipped.row.priority)
        }
        let stored = try sources.events.encryptedEvents(taken.map(\.row.event), in: txn)
        let byEvent = Dictionary(stored.map { ($0.event.nid, $0) }, uniquingKeysWith: { first, _ in first })
        var summary = WaitingRunSummary()
        for candidate in taken {
            guard let event = byEvent[candidate.row.event] else {
                continue
            }
            summary.attempted += 1
            let source = held[candidate.session].map { SessionSource.held($0, named: candidate.session) } ?? .lookUp
            if case .decrypted = try decrypt(event.event, in: event.room, prepared: nil, source: source, txn: &txn) {
                summary.decrypted += 1
            }
        }
        return WaitingRun(summary: summary, leftOver: beyond)
    }
}

/// The sessions one transaction delivered, in delivery order without repeats.
struct WaitingSessions: Sendable {
    /// The sessions.
    private(set) var sessions: [FabricCore.MegolmSessionId] = []
    /// The sessions already noted.
    private var seen: Set<FabricCore.MegolmSessionId> = []

    /// Notes a delivered session.
    mutating func note(_ session: FabricCore.MegolmSessionId) {
        if seen.insert(session).inserted {
            sessions.append(session)
        }
    }
}

/// What the inline decryption of waiting events did in one transaction.
package struct LateKeySummary: Sendable, Equatable {
    /// Waiting events attempted.
    package var attempted = 0
    /// Waiting events decrypted.
    package var decrypted = 0
    /// Sessions marked for the re-decryption job.
    package var deferredSessions = 0
    /// Waiting events of the delivered sessions a held key should have decrypted and did not (logged as an error).
    package var unapplied = 0

    /// An empty summary.
    package init() {}

    /// A summary from its parts.
    init(attempted: Int, decrypted: Int, deferredSessions: Int, unapplied: Int = 0) {
        self.attempted = attempted
        self.decrypted = decrypted
        self.deferredSessions = deferredSessions
        self.unapplied = unapplied
    }
}

/// The outcome of one bounded run over waiting events.
struct WaitingRun {
    /// What was attempted and decrypted.
    let summary: WaitingRunSummary
    /// Sessions with waiting events beyond the run, with their most urgent priority.
    let leftOver: [FabricCore.MegolmSessionId: RedecryptPriority]
}

/// The counts of one run.
struct WaitingRunSummary {
    /// Events attempted.
    var attempted = 0
    /// Events decrypted.
    var decrypted = 0
}

/// One waiting event considered for a run.
private struct WaitingCandidate {
    /// Its session.
    let session: FabricCore.MegolmSessionId
    /// Its row.
    let row: WaitingEvent
}
