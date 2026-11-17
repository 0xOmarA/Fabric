internal import FabricCore
package import FabricStore

/// When an evicted message leaves its `search_kept` row, and when eviction must wait (DC 3.6 "search_kept";
/// search-spec-proposal.md#the-search-engine-contract 3).
///
/// The rule reads the store's own rows only: the store's writer never has the search file attached (the search file's
/// writer and readers attach it on connections of their own), so a chunk cannot ask the file whether it holds a
/// record. Instead:
/// - **Which row.** An evicted event that is a message (not state; a type the search file indexes), not redacted and
///   with an effective content version keeps a row at that version, read just before the chunk deletes the event.
///   Wherever the old index holds the message with text, that is the row today's rule (`oldIndexVersion`) writes;
///   it does not read `search_doc`, so it holds when `search` 4 drops the old tables. A message the search file holds
///   no record of (one with no text) gets a row too, which no hit ever cites; the writer's reconciliation deletes it.
/// - **When to wait.** While a search file exists (`SearchStateKey.salt`), a message stays in place until the file
///   holds its record as the store last told it: until the move has finished for that file (`moved` equal to its
///   salt), and while an outbox row for it is newer than the file's applied commit as the store saw it
///   (`appliedCommit`). An evicted message's text is then always in the file already, so no message is lost to
///   eviction in the move's window or between a change and the writer's applying it; with no search file, nothing
///   waits and the old index's own rule applies, as before.
///
/// ```swift
/// let held = try SearchKeptTrigger.held(among: events, in: txn)            // the participant's `heldInPlace`
/// if let version = try SearchKeptTrigger.keptVersion(of: event, in: txn) { // before the chunk deletes it
///     try SearchKeptRows.keep(id, room: roomNid, version: version, in: &txn)
/// }
/// ```
package enum SearchKeptTrigger {
    /// The event types whose messages the search file indexes (an encrypted event counts once it has a decrypted
    /// effective version).
    static let messageTypes: Set<String> = [
        "m.room.message", "m.room.encrypted", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start",
    ]

    /// The version `event`'s kept row takes when it is evicted, nil when it takes none.
    package static func keptVersion(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [UInt8]? {
        guard let stored = try txn.query(StoredSearchEventQuery.byNid, event).first else {
            return nil
        }
        return keptVersion(of: stored)
    }

    /// The version a stored event's kept row takes, nil when it takes none.
    static func keptVersion(of stored: StoredSearchEvent) -> [UInt8]? {
        guard !stored.isState, messageTypes.contains(stored.type), case .none = stored.redaction,
            case .present(let version, _) = stored.effective
        else {
            return nil
        }
        return version
    }

    /// The version today's rule keeps: the old index's document of `event`, when it has text; nil when the old index
    /// holds no text document of it, or its tables are gone. Kept for the comparison of the two rules until `search` 4.
    package static func oldIndexVersion(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [UInt8]? {
        guard try OldIndexTables.present(in: txn), case .document(let document, hasText: true) = try StoredStanding.read(event, in: txn)
        else {
            return nil
        }
        return document.version
    }

    /// The events among `events` that must stay in place because the search file may not hold their record yet.
    package static func held(among events: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> Set<EventNid> {
        guard let salt = try txn.query(SearchStateBlobQuery.value, SearchStateKey.salt.rawValue).first else {
            return []
        }
        let moved = try txn.query(SearchStateBlobQuery.value, SearchStateKey.moved.rawValue).first == salt
        let applied = try txn.query(SearchStateIntegerQuery.value, SearchStateKey.appliedCommit.rawValue).first ?? 0
        var held: Set<EventNid> = []
        for event in events {
            guard try keptVersion(of: event, in: txn) != nil else {
                continue
            }
            guard moved else {
                held.insert(event)
                continue
            }
            if case .interned(let id) = try txn.identifier(of: event),
                try !txn.query(SearchOutboxNewerQuery.row, Parameters(id.rawValue, applied)).isEmpty
            {
                held.insert(event)
            }
        }
        return held
    }
}

/// Whether the old index's tables are still in the store (`search` 3 has them; `search` 4 drops them).
enum OldIndexTables {
    /// True while `search_doc` exists.
    static func present<Store: SearchReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> Bool {
        !(try store.query(OldIndexTablesQuery.document, NoBindings())).isEmpty
    }
}

/// Reads whether `search_doc` exists.
enum OldIndexTablesQuery: StoreQuery {
    /// The document table.
    case document

    /// No parameters.
    typealias Bindings = NoBindings
    /// A hit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM sqlite_schema WHERE type = 'table' AND name = 'search_doc'" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One blob value of `search_state`.
enum SearchStateBlobQuery: StoreQuery {
    /// By key.
    case value

    /// The key.
    typealias Bindings = String
    /// The value.
    typealias Row = [UInt8]

    /// The SQL; a seek on the primary key.
    var sql: StaticString { "SELECT value FROM search_state WHERE key = ?1 AND typeof(value) = 'blob'" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// One integer value of `search_state`.
enum SearchStateIntegerQuery: StoreQuery {
    /// By key.
    case value

    /// The key.
    typealias Bindings = String
    /// The value.
    typealias Row = Int64

    /// The SQL; a seek on the primary key.
    var sql: StaticString { "SELECT value FROM search_state WHERE key = ?1 AND typeof(value) = 'integer'" }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Whether an outbox row for an event is newer than a commit.
enum SearchOutboxNewerQuery: StoreQuery {
    /// One event.
    case row

    /// The event ID and the commit.
    typealias Bindings = Parameters<String, Int64>
    /// A hit.
    typealias Row = Int64

    /// The SQL; a seek on `search_outbox_event`.
    var sql: StaticString { "SELECT 1 FROM search_outbox WHERE event_id = ?1 AND written_commit > ?2" }
    /// `search`.
    var module: SchemaModuleID { .search }
}
