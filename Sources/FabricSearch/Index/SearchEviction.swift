package import FabricCore
package import FabricStore
internal import os

/// The message index's part in the compaction job (DC 14.4 "Redaction, room forget, eviction", DC 16): the documents
/// and pending rows of deleted events go inline in the deleting chunk, the room's coverage counters move by the same
/// exact deltas the projection uses and its reach is read again from the room's top item (an eviction gap there makes
/// it `gapsRemain`), and once per run one FTS5 `merge` step tidies the segments (DC 14.4 "FTS merge").
///
/// FTS5 damage met here degrades search only, as in the projection: the deletions are retried without touching
/// `search_fts`, whose stale rows the requested rebuild empties.
///
/// FabricSync declares the job's participant protocol, which this target cannot import (DC 1.3), so the runtime's
/// participant calls these two functions.
///
/// An evicted message that was searchable leaves its `search_kept` row in the same chunk (DC 3.6 "search_kept"), so
/// the store keeps vouching for it after its event row is gone; a forgotten room's messages leave none.
///
/// ```swift
/// try SearchEviction.eventsDeleted(events, room: room, roomNid: nid, cause: .evicted, in: &txn)
/// ```
package enum SearchEviction {
    /// Removes the deleted events' rows and updates the room's coverage; an evicted event with an indexed document
    /// gets its `search_kept` row at the document's content version. Runs after the chunk deleted the events' own
    /// rows and before their interned numbers are released, so each event's ID is still readable.
    package static func eventsDeleted(
        _ events: [EventNid], room: RoomId, roomNid: RoomNid, cause: SearchDeletionCause, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let deletion = DeletedEvents(room: room, roomNid: roomNid, events: events)
        var standings: [EventNid: StoredStanding] = [:]
        for event in deletion.events {
            standings[event] = try StoredStanding.read(event, in: txn)
        }
        if case .evicted = cause {
            for event in deletion.events {
                guard case .document(let document, hasText: true) = standings[event],
                    case .interned(let id) = try txn.identifier(of: event)
                else {
                    continue
                }
                try SearchKeptRows.keep(id, room: roomNid, version: document.version, in: &txn)
            }
        }
        let deltas: [RoomNid: CoverageCounts]
        do throws(StoreFailure) {
            deltas = try txn.isolated(.room(deletion.room)) { inner throws(StoreFailure) in
                try Self.remove(deletion, standings: standings, fullText: .intact, in: &inner)
            }
        } catch .corruptProjection(SearchIndex.name) {
            Log.search.error("search index damaged while evicting; documents removed and a rebuild requested")
            deltas = try Self.remove(deletion, standings: standings, fullText: .damaged, in: &txn)
            try SearchVerificationJob.requestRebuild(of: .messageIndex, in: &txn)
        }
        try CoverageUpdate.apply(deltas.filter { !$0.value.isZero }, reachRooms: [deletion.roomNid], in: &txn)
    }

    /// One FTS5 `merge` step of the message index; returns whether it wrote anything.
    package static func mergeStep(in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        let before = try txn.query(SearchChangesQuery.total, NoBindings()).first ?? 0
        do throws(StoreFailure) {
            try txn.isolated(.account) { inner throws(StoreFailure) in try SearchCompaction.mergeStep(in: &inner) }
        } catch .corruptProjection(SearchIndex.name) {
            Log.search.error("search index damaged during its merge step; a rebuild is requested")
            try SearchVerificationJob.requestRebuild(of: .messageIndex, in: &txn)
            return true
        }
        let after = try txn.query(SearchChangesQuery.total, NoBindings()).first ?? 0
        return after > before
    }

    /// Removes every row of the deleted events and returns the coverage change.
    private static func remove(
        _ deletion: DeletedEvents, standings: [EventNid: StoredStanding], fullText: FullTextCondition, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> [RoomNid: CoverageCounts] {
        var deltas: [RoomNid: CoverageCounts] = [:]
        for event in deletion.events {
            let old = standings[event] ?? .none
            try IndexTransition(event: event, container: deletion.roomNid, old: old, fullText: fullText).apply(
                .notCounted, decision: .deferred(.retry), receiveLimit: ServerInstant(milliseconds: 0), deltas: &deltas, in: &txn)
        }
        return deltas
    }
}

/// Why a compaction chunk deleted events, as search sees it.
package enum SearchDeletionCause: Sendable, Equatable {
    /// Store budget eviction: the server still holds the events; a searchable one keeps its `search_kept` row.
    case evicted
    /// The person forgot the room: nothing of it stays searchable, and its `search_kept` rows go too
    /// (`SearchKeptRows.deleteRows(of:limit:in:)`, from the forgotten-rooms phase).
    case roomForgotten
}

/// The events one chunk deleted, in one room.
private struct DeletedEvents {
    /// The room.
    let room: RoomId
    /// Its integer.
    let roomNid: RoomNid
    /// The events.
    let events: [EventNid]
}

/// The connection's running count of changed rows, which tells whether a merge step wrote anything.
enum SearchChangesQuery: StoreQuery {
    /// Now.
    case total

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT total_changes()" }
    /// `search`.
    var module: SchemaModuleID { .search }
}
