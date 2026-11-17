package import FabricCore
package import FabricStore

/// The store's word on one search hit before it is shown or returned to a program (the lead's decision of
/// 2026-11-17; DC 3.6 "search_kept"): the search file is advisory, the account store is the authority. A message the
/// store holds is vouched for by its event row; one whose event row is gone, by its `search_kept` row. Anything the
/// store cannot vouch for is not shown and goes to the damage sink.
///
/// `check` is the message half. `conversationShown` is the conversation half: a conversation whose forget the
/// compaction job is still carrying out shows nothing (its kept rows are deleted in chunks, so some are still there),
/// and once the job has removed its mark every kept row of it is gone, so its evicted hits find none. A conversation
/// the person left or was banned from stays searchable up to the leave, as its history is still shown (the lead's
/// decision of 2026-11-17).
///
/// ```swift
/// guard try SearchVouch.conversationShown(hit.record.room, in: snapshot),
///     case .shown = try SearchVouch.check(hit.record.event, of: hit.record.room, recordVersion: hit.record.contentVersion, in: snapshot)
/// else { … }
/// ```
package enum SearchVouch {
    /// What the store says about a hit.
    package enum Verdict: Sendable, Equatable {
        /// The store vouches for the hit at the record's version.
        case shown
        /// Not shown, for this reason; the reader reports it to the damage sink.
        case notShown(Refusal)
    }

    /// Why the store does not vouch for a hit.
    package enum Refusal: Sendable, Equatable {
        /// The event is stored and redacted.
        case redacted
        /// The event is stored at another content version than the record (an edit, a late decryption): the record is
        /// older or newer than the store.
        case otherVersion
        /// The event row is gone and its `search_kept` row says another version, or that an edit replaced it.
        case keptOtherVersion
        /// The store holds the message, or its `search_kept` row, in another conversation than the record names.
        case otherConversation
        /// Neither an event row nor a `search_kept` row: the store knows nothing that vouches for it (a redaction of
        /// an evicted message deleted its row, or the record was never the store's).
        case unknown
    }

    /// The verdict on the record of `event` in `room` at `recordVersion` (its full content version).
    package static func check(_ event: EventId, of room: RoomId, recordVersion: [UInt8], in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> Verdict
    {
        let roomNid: RoomNid? =
            switch try snapshot.lookup(room) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        if case .interned(let reference) = try snapshot.lookup(event),
            let stored = try snapshot.query(StoredSearchEventQuery.byNid, reference.nid).first
        {
            guard stored.room == roomNid else {
                return .notShown(.otherConversation)
            }
            if case .redacted = stored.redaction {
                return .notShown(.redacted)
            }
            guard case .present(let version, _) = stored.effective, version == recordVersion else {
                return .notShown(.otherVersion)
            }
            return .shown
        }
        guard let kept = try SearchKeptRows.fact(of: event, in: snapshot) else {
            return .notShown(.unknown)
        }
        guard kept.room == roomNid else {
            return .notShown(.otherConversation)
        }
        guard case .current = kept.state, kept.version == SearchModule.keptVersion(recordVersion) else {
            return .notShown(.keptOtherVersion)
        }
        return .shown
    }

    /// Whether `room`'s hits may be shown: false from the transaction that records its forget until the compaction job
    /// has deleted its history and removed the mark (FabricSync's `ForgottenRooms`, whose mark this reads: one seek on
    /// `job_mark`'s primary key).
    package static func conversationShown(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try snapshot.query(ForgottenConversationQuery.ofRoom, Array(room.rawValue.utf8)).isEmpty
    }
}

/// Whether the compaction job's forget mark of one room is stored. The job's name is written here as text because
/// FabricSearch does not see FabricSync's `CompactionJob.name`; `SearchKeptTests` fails if the two part.
enum ForgottenConversationQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room ID's bytes, the mark's item.
    typealias Bindings = [UInt8]
    /// A hit.
    typealias Row = Int64

    /// The SQL; a seek on `job_mark`'s primary key.
    var sql: StaticString { "SELECT 1 FROM job_mark WHERE job = 'compaction' AND item = ?1" }
    /// `search`, reading FabricWork's table.
    var module: SchemaModuleID { .search }
}
