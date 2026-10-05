internal import FabricCore
internal import FabricStore
internal import FabricWork
internal import Synchronization

/// One run of `SearchIndex.apply` over a transaction's marks.
struct SearchIndexRun {
    /// The classifier.
    let classifier: SearchClassifier
    /// The homeserver clock reading that bounds document timestamps.
    let receiveLimit: ServerInstant
    /// The per-transaction inline budget.
    let budget: InlineIndexBudget

    /// The input kinds whose `.event` scopes name events to re-examine.
    static let eventKinds: [InputKind] = [.timeline, .decryption, .relations, .redactions]

    /// Re-examines the events the marks name, writes their rows, and updates coverage.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        var changed: [ExaminedEvent] = []
        var seen = Set<EventNid>()
        for kind in Self.eventKinds {
            for case .event(_, let eventId) in dirty.scopes(of: kind) {
                guard case .interned(let reference) = try txn.lookup(eventId), seen.insert(reference.nid).inserted,
                    let examined = try examine(reference, in: txn)
                else {
                    continue
                }
                changed.append(examined)
            }
        }
        let commit = try txn.query(PendingCommitQuery.next, NoBindings()).first ?? 0
        let ordered = changed.sorted { $0.newestFirstKey > $1.newestFirstKey }
        var deltas: [RoomNid: CoverageCounts] = [:]
        if !ordered.isEmpty {
            let interval = Signposts.begin(.searchIndex)
            defer { interval.end() }
            let blind = BlindTokenizer(key: try txn.derivedKey(.searchIndex))
            for examined in ordered {
                let decision = decide(examined.classification, commit: commit, blind: blind, in: txn)
                try examined.transition.apply(
                    examined.classification, decision: decision, receiveLimit: receiveLimit, deltas: &deltas, in: &txn)
            }
        }
        try CoverageUpdate.apply(deltas.filter { !$0.value.isZero }, reachRooms: try reachRooms(dirty, in: txn), in: &txn)
        try leaveReconcileMarks(dirty, in: &txn)
    }

    /// The event's classification and rows, or nil when its document already holds its current content version.
    private func examine(_ reference: EventReference, in txn: borrowing WriteTransaction) throws(StoreFailure) -> ExaminedEvent? {
        if let document = try txn.query(DocumentByEventQuery.byEvent, reference.nid).first,
            let current = try txn.query(ContentVersionQuery.byNid, reference.nid).first, current.version == document.version
        {
            return nil
        }
        let old = try StoredStanding.read(reference.nid, in: txn)
        let classification = try classifier.classify(reference.nid, in: txn)
        return ExaminedEvent(
            transition: IndexTransition(event: reference.nid, container: reference.container, old: old),
            classification: classification)
    }

    /// Indexes an indexable event now while the budget lasts, else defers it as `overBudget`.
    private func decide(
        _ classification: SearchClassification, commit: Int64, blind: BlindTokenizer, in txn: borrowing WriteTransaction
    ) -> IndexingDecision {
        guard case .indexable(let counted, let text) = classification else {
            return .deferred(.overBudget)
        }
        guard text.utf8.count <= InlineIndexBudget.textLimit, budget.take(commit: commit) else {
            return .deferred(.overBudget)
        }
        guard case .interned(let room) = (try? txn.identifier(of: counted.room)) ?? .notInterned else {
            return .deferred(.retry)
        }
        return .tokens(DocumentTokens.column(of: text, room: room, blind: blind))
    }

    /// The rooms whose timeline changed, whose coverage reach is read again.
    private func reachRooms(_ dirty: DirtySet, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<RoomNid> {
        var rooms = Set<RoomNid>()
        for scope in dirty.scopes(of: .timeline) {
            guard case .inside(let roomId) = scope.room, case .interned(let room) = try txn.lookup(roomId) else {
                continue
            }
            rooms.insert(room)
        }
        return rooms
    }

    /// Leaves a reconcile mark for each room whose relations changed at room scope only (a relations rebuild),
    /// so the job compares that room's events with their documents in chunks.
    private func leaveReconcileMarks(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let scopes = dirty.scopes(of: .relations)
        let roomsWithEvents = Set(scopes.compactMap { scope -> RoomId? in
            guard case .event(let room, _) = scope else {
                return nil
            }
            return room
        })
        for case .room(let roomId) in scopes where !roomsWithEvents.contains(roomId) {
            guard case .interned(let room) = try txn.lookup(roomId) else {
                continue
            }
            try SearchIndexJob.markReconcile(room, in: &txn)
        }
    }
}

/// One re-examined event: its rows before and what it should become.
private struct ExaminedEvent {
    /// The transition from the stored rows.
    let transition: IndexTransition
    /// The new classification.
    let classification: SearchClassification

    /// Newest message first, so the inline budget goes to the messages a search shows first; uncounted events
    /// sort last (they never take budget).
    var newestFirstKey: Int64 {
        classification.counted?.originTimestamp ?? Int64.min
    }
}

/// The inline indexing budget of one transaction (DC 14.4, backbone 2.3): at most `eventLimit` documents of at
/// most `textLimit` bytes each are tokenised inside the writer's transaction; the rest go to the job.
///
/// The budget is per transaction, identified by the commit it will become (`commit_seq + 1`), because a
/// transaction may run the projection several times (per-room savepoints, then the rest); a savepoint rollback
/// can leave the count higher than the documents kept, which only defers more work to the job.
final class InlineIndexBudget: Sendable {
    /// Documents per transaction.
    static let eventLimit = 64
    /// UTF-8 bytes of text per inline document.
    static let textLimit = 4_096

    /// The commit counted and the documents taken in it.
    private let state = Mutex(BudgetState(commit: 0, taken: 0))

    /// An unused budget.
    init() {}

    /// Takes one document from `commit`'s budget; false once it is spent.
    func take(commit: Int64) -> Bool {
        state.withLock { state in
            if state.commit != commit {
                state = BudgetState(commit: commit, taken: 0)
            }
            guard state.taken < Self.eventLimit else {
                return false
            }
            state.taken += 1
            return true
        }
    }
}

/// The documents one commit has taken from the inline budget.
private struct BudgetState: Sendable {
    /// The commit.
    var commit: Int64
    /// Documents taken.
    var taken: Int
}

/// Normalises, tokenises and hashes one document's text into its `tokens` column (DC 14.3).
enum DocumentTokens {
    /// The space-separated blind tokens of `text` plus `room`'s room token.
    static func column(of text: String, room: RoomId, blind: BlindTokenizer) -> String {
        blind.documentColumn(of: SearchTokenizer.documentTokens(of: SearchNormalizer.normalize(text)), room: room)
    }
}

extension CoverageCounts {
    /// Whether every counter is zero.
    var isZero: Bool { self == .zero }
}
