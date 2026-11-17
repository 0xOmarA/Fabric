package import FabricCore
package import FabricStore

/// The store's word on one search hit before it is shown or returned to a program (the lead's decision of
/// 2026-11-17; DC 3.6 "search_kept"): the search file is advisory, the account store is the authority. A message the
/// store holds is vouched for by its event row; one whose event row is gone, by its `search_kept` row. Anything the
/// store cannot vouch for is not shown and goes to the damage sink.
///
/// This checks the message only. Whether the conversation may still be read (forgotten, or no longer readable) is the
/// reader's other half of the rule and is not decided here.
///
/// ```swift
/// guard case .shown = try SearchVouch.check(hit.record.event, recordVersion: hit.record.contentVersion, in: snapshot) else { … }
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
        /// Neither an event row nor a `search_kept` row: the store knows nothing that vouches for it (a redaction of
        /// an evicted message deleted its row, or the record was never the store's).
        case unknown
    }

    /// The verdict on the record of `event` at `recordVersion` (its full content version).
    package static func check(_ event: EventId, recordVersion: [UInt8], in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> Verdict
    {
        if case .interned(let reference) = try snapshot.lookup(event),
            let stored = try snapshot.query(StoredSearchEventQuery.byNid, reference.nid).first
        {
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
        guard case .current = kept.state, kept.version == SearchModule.keptVersion(recordVersion) else {
            return .notShown(.keptOtherVersion)
        }
        return .shown
    }
}
