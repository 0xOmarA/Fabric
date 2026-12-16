internal import FabricCore
internal import FabricStore

/// The rows one event holds in the index now.
enum StoredStanding: Sendable {
    /// No row: the event is not counted.
    case none
    /// A document; `hasText` says whether it has an FTS5 row (an unindexable event's document has none).
    case document(StoredDocument, hasText: Bool)
    /// A pending row.
    case pending(StoredPending)

    /// The standing these rows mean.
    var standing: SearchStanding {
        switch self {
        case .none: .notCounted
        case .document(_, let hasText): hasText ? .indexed : .unindexable
        case .pending(let row): row.reason == .awaitingPlaintext ? .waitingForKeys : .pending
        }
    }

    /// The rows of `event` as `store` holds them; a document's text is opened to tell an indexed document from an
    /// unindexable one.
    static func read<Store: SearchReading & ~Copyable>(_ event: EventNid, in store: borrowing Store) throws(StoreFailure)
        -> StoredStanding
    {
        if let document = try store.query(SearchTableSQL.documentByEvent, event).first {
            let text = try store.unseal(document.text, column: SearchDocText.column, rowKey: SearchDocText.rowKey(event))
            return .document(document, hasText: !text.isEmpty)
        }
        if let pending = try store.query(SearchTableSQL.pendingByEvent, event).first {
            return .pending(pending)
        }
        return .none
    }
}

/// Whether FTS5 statements may run in this write.
///
/// A statement on `search_fts` failing with `SQLITE_CORRUPT_VTAB` (D15) must degrade search only (DC failure
/// table), so the writer's projection and the `searchIndex` job retry their work with `damaged`, which never
/// touches `search_fts`, and leave the rebuild request in the same transaction.
enum FullTextCondition: Sendable {
    /// FTS5 statements run.
    case intact
    /// FTS5 reported damage in this transaction: no statement touches `search_fts`; indexable events stay pending
    /// and a removed document's FTS5 row is left behind for the rebuild's `delete-all` (the post-filter discards
    /// such a row's candidates, because it verifies every candidate against its document's sealed text).
    case damaged
}

/// How an indexable event is written.
enum IndexingDecision: Sendable {
    /// Write the document now with this `tokens` column (inline within the budget, or tokens the job computed).
    case tokens(String)
    /// Leave a pending row with this reason for the back-fill job.
    case deferred(SearchPendingReason)
}

/// Applies one event's classification to the index rows and records the coverage change (DC 14.4).
///
/// Every counted event ends with exactly one row: a document (with an FTS5 row when it has text) or a pending
/// row; an uncounted event ends with none. The coverage delta is the old standing's counter minus one and the
/// new standing's plus one, so the counters stay equal to the rows by construction.
///
/// With `fullText` `damaged` no statement touches `search_fts`: an indexable event is postponed as
/// `search_pending(retry)` whatever the decision, and a document's FTS5 row is not deleted.
struct IndexTransition {
    /// The event.
    let event: EventNid
    /// The room its coverage counts in when no row names one (the event's container).
    let container: RoomNid
    /// The rows before.
    let old: StoredStanding
    /// Whether FTS5 statements may run.
    let fullText: FullTextCondition

    /// Writes `classification` with `decision` for an indexable event, adding the coverage change to `deltas`;
    /// returns the standing written (`pending` for an indexable event means it was deferred).
    @discardableResult
    func apply(
        _ classification: SearchClassification, decision: IndexingDecision, receiveLimit: ServerInstant,
        deltas: inout [RoomNid: CoverageCounts], in txn: inout WriteTransaction
    ) throws(StoreFailure) -> SearchStanding {
        let newStanding = try write(classification, decision: decision, receiveLimit: receiveLimit, in: &txn)
        let oldRoom: RoomNid =
            switch old {
            case .document(let document, _): document.room
            case .pending, .none: classification.counted?.room ?? container
            }
        deltas[oldRoom, default: .zero].add(old.standing, -1)
        deltas[classification.counted?.room ?? container, default: .zero].add(newStanding, 1)
        return newStanding
    }

    /// Writes the rows and returns the standing they mean.
    private func write(
        _ classification: SearchClassification, decision: IndexingDecision, receiveLimit: ServerInstant,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> SearchStanding {
        switch classification {
        case .notCounted:
            try removeDocument(in: &txn)
            try removePending(in: &txn)
            return .notCounted
        case .waiting:
            try removeDocument(in: &txn)
            try txn.execute(SearchTableSQL.upsertPending, Parameters(event, SearchPendingReason.awaitingPlaintext), effect: .bookkeeping)
            return .waitingForKeys
        case .unindexable(let counted):
            guard try putDocument(counted, text: "", kind: .message, tokens: nil, receiveLimit: receiveLimit, in: &txn) else {
                return try postpone(.retry, in: &txn)
            }
            try removePending(in: &txn)
            return .unindexable
        case .indexable(let counted, let text, let kind):
            switch decision {
            case .deferred(let reason):
                return try postpone(reason, in: &txn)
            case .tokens(let column):
                guard case .intact = fullText else {
                    return try postpone(.retry, in: &txn)
                }
                guard try putDocument(counted, text: text, kind: kind, tokens: column, receiveLimit: receiveLimit, in: &txn) else {
                    return try postpone(.retry, in: &txn)
                }
                try removePending(in: &txn)
                return .indexed
            }
        }
    }

    /// Replaces any document by a pending row of `reason`.
    private func postpone(_ reason: SearchPendingReason, in txn: inout WriteTransaction) throws(StoreFailure) -> SearchStanding {
        try removeDocument(in: &txn)
        try txn.execute(SearchTableSQL.upsertPending, Parameters(event, reason), effect: .bookkeeping)
        return .pending
    }

    /// Writes the event's document of `kind` (reusing its key, else allocating one) and its FTS5 row when `tokens` is
    /// given; false when no key is free near the event's millisecond.
    private func putDocument(
        _ counted: CountedEvent, text: String, kind: SearchDocumentKind, tokens: String?, receiveLimit: ServerInstant,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Bool {
        let sealed = try txn.seal(Array(text.utf8), column: SearchDocText.column, rowKey: SearchDocText.rowKey(event))
        let key: SearchDocKey
        switch old {
        case .document(let document, let hasText):
            key = document.key
            if hasText, case .intact = fullText {
                try txn.execute(SearchTableSQL.deleteIndexRow, key.rawValue, effect: .bookkeeping)
            }
            try txn.execute(
                SearchTableSQL.updateDocument, Parameters(counted.room, counted.version, sealed, kind, key.rawValue), effect: .bookkeeping)
        case .pending, .none:
            let timestamp = ClampedTimestamp(counted.originTimestamp, receivedBy: receiveLimit)
            guard let free = try DocumentKeys.free(near: timestamp, in: txn) else {
                return false
            }
            key = free
            try txn.execute(
                SearchTableSQL.insertDocument, Parameters(key.rawValue, event, counted.room, counted.version, sealed, kind), effect: .bookkeeping)
            // The event is stored again: its row vouches for it, not a kept fact (DC 3.6 "search_kept").
            if case .interned(let id) = try txn.identifier(of: event) {
                try SearchKeptRows.forget(id, in: &txn)
            }
        }
        if let tokens {
            try txn.execute(SearchTableSQL.insertIndexRow, Parameters(key.rawValue, tokens), effect: .bookkeeping)
        }
        return true
    }

    /// Deletes the event's document and its FTS5 row, if it has them (redaction, eviction, forget: always
    /// inline, SEARCH-04); with FTS5 damaged only the document and its sealed text go, and the rebuild empties
    /// `search_fts`.
    private func removeDocument(in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .document(let document, let hasText) = old else {
            return
        }
        if hasText, case .intact = fullText {
            try txn.execute(SearchTableSQL.deleteIndexRow, document.key.rawValue, effect: .bookkeeping)
        }
        try txn.execute(SearchTableSQL.deleteDocument, document.key.rawValue, effect: .bookkeeping)
    }

    /// Deletes the event's pending row, if it has one.
    private func removePending(in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .pending = old else {
            return
        }
        try txn.execute(SearchTableSQL.deletePending, event, effect: .bookkeeping)
    }
}

/// The sealed `search_doc.text` column (DC 2.4): the row key is the event's integer, so a text moved to another
/// event's row fails authentication.
enum SearchDocText {
    /// `search.search_doc.text`.
    static let column = SealedColumn(module: .search, table: "search_doc", column: "text")

    /// The eight big-endian bytes of the event's integer.
    static func rowKey(_ event: EventNid) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: event.value >> (Int64($0) * 8)) }
    }
}

/// Allocation of document keys: the lowest free tie counter of the event's clamped millisecond (DC 14.3).
enum DocumentKeys {
    /// How many earlier milliseconds are tried when one is full (65,536 events in one millisecond).
    static let fallbackMilliseconds = 64

    /// The lowest free key of `timestamp`'s millisecond, else of the nearest earlier millisecond with room;
    /// nil when every tried millisecond is full.
    static func free(near timestamp: ClampedTimestamp, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchDocKey? {
        var millisecond: ClampedTimestamp? = timestamp
        for _ in 0...fallbackMilliseconds {
            guard let current = millisecond else {
                return nil
            }
            let first = SearchDocKey.first(of: current)
            let last = SearchDocKey.last(of: current)
            if try txn.query(SearchTableSQL.keyTaken, first.rawValue).isEmpty {
                return first
            }
            if let gap = try txn.query(SearchTableSQL.firstGap, Parameters(first.rawValue, last.rawValue)).first {
                return SearchDocKey(rawValue: gap)
            }
            millisecond = current.previous
        }
        return nil
    }
}
