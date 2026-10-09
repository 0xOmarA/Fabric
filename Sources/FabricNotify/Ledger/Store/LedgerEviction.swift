internal import FabricCore
package import FabricStore
package import FabricSync

/// The notification ledger's part in DC 16's eviction (PN 1.7.3, row "DC evicts a timeline range"):
///
/// - a range beside a gap whose notification gap fill is open is never evicted (the fill's gap would take the range's
///   token and page through history the user has seen, while its mention waits);
/// - the room's horizon moves up to the first kept item in the evicting transaction, so every event a later page brings
///   back sorts below it and is never a notification candidate again (PN-S47, PN-T14);
/// - a candidate not yet pruned keeps its event's integer (`event_ref`), since its notification identifier names it.
///
/// ```swift
/// let participants: [any EvictionParticipant] = [LedgerEvictionParticipant(), ...]
/// ```
package struct LedgerEvictionParticipant: EvictionParticipant {
    /// The participant.
    package init() {}

    /// Refuses a range whose older neighbour is a gap with open gap work.
    package func admits(_ candidate: EvictionCandidate, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .gap(let gap) = candidate.olderNeighbour else {
            return true
        }
        return try !txn.query(GapWorkQuery.ofRoom, candidate.roomNid).contains { $0.gap == gap }
    }

    /// The events a candidate names, as its subject or its thread root.
    package func referencedIntegers(among events: [EventNid], room: RoomNid, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Set<EventNid>
    {
        var named = Set<EventNid>()
        for event in events {
            for probe in CandidateReferenceProbe.allCases where !(try txn.query(probe, Parameters(room, event))).isEmpty {
                named.insert(event)
                break
            }
        }
        return named
    }

    /// Moves the room's horizon up to the first kept item, unless it is already there or above.
    package func rangeEvicted(_ range: EvictedRange, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let horizon = try txn.query(HorizonQuery.ofRoom, range.roomNid).first else {
            return
        }
        let raised = range.keptFrom.bytes
        guard horizon.key.lexicographicallyPrecedes(raised) else {
            return
        }
        let commit = try txn.storeMeta().commitSeq.value &+ 1
        try txn.execute(
            HorizonWrite.upsert, Parameters(range.roomNid, raised, HorizonCause.eviction, commit, horizon.membershipEpoch),
            effect: CandidateStore.effect(range.room))
    }
}

/// Whether a candidate names an event.
enum CandidateReferenceProbe: StoreQuery, CaseIterable {
    /// As its subject.
    case subject
    /// As its thread root.
    case threadRoot

    /// The room and the event.
    typealias Bindings = Parameters<RoomNid, EventNid>
    /// A hit.
    typealias Row = Int64

    /// The SQL; the subject through the primary key, the thread root through `notify_candidate_open`'s prefix.
    var sql: StaticString {
        switch self {
        case .subject: "SELECT 1 FROM notify_candidate WHERE room_nid = ?1 AND subject_nid = ?2 LIMIT 1"
        case .threadRoot: "SELECT 1 FROM notify_candidate WHERE room_nid = ?1 AND thread_kind = 2 AND thread_root_nid = ?2 LIMIT 1"
        }
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
