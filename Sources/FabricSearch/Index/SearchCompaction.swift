package import FabricCore
package import FabricStore
internal import os

/// Maintenance of the account's original message index (DC 14.4). A forgotten room loses its
/// documents in the same transaction as its events. Damage to FTS triggers a rebuild while the
/// deletion of the underlying rows continues.
package enum SearchCompaction {
    /// Removes the deleted events' rows of the old index and updates the room's coverage. Runs after the chunk deleted
    /// the events' own rows and before their interned numbers are released, so each event's ID is still readable.
    /// Once `search` 4 has dropped the old index's tables there is nothing of it to remove.
    package static func eventsForgotten(
        _ events: [EventNid], room: RoomId, roomNid: RoomNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard try txn.query(OldIndexTablesQuery.document, NoBindings()).first != nil else {
            return
        }
        var standings: [EventNid: StoredStanding] = [:]
        for event in events {
            standings[event] = try StoredStanding.read(event, in: txn)
        }
        let deltas: [RoomNid: CoverageCounts]
        do throws(StoreFailure) {
            deltas = try txn.isolated(.room(room)) { inner throws(StoreFailure) in
                try Self.remove(events, room: roomNid, standings: standings, fullText: .intact, in: &inner)
            }
        } catch .corruptProjection(SearchIndex.name) {
            Log.search.error("search index damaged during room cleanup, documents removed and a rebuild requested")
            deltas = try Self.remove(events, room: roomNid, standings: standings, fullText: .damaged, in: &txn)
            try SearchVerificationJob.requestRebuild(of: .messageIndex, in: &txn)
        }
        try CoverageUpdate.apply(deltas.filter { !$0.value.isZero }, reachRooms: [roomNid], in: &txn)
    }

    /// One FTS5 merge of up to 500 pages. Report whether it wrote anything.
    package static func mergeStep(in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard try txn.query(OldIndexTablesQuery.document, NoBindings()).first != nil else {
            return false
        }
        let before = try txn.query(SearchChangesQuery.total, NoBindings()).first ?? 0
        do throws(StoreFailure) {
            try txn.isolated(.account) { inner throws(StoreFailure) in
                try inner.execute(IndexMaintenance.merge, NoBindings(), effect: .bookkeeping)
            }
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
        _ events: [EventNid], room roomNid: RoomNid, standings: [EventNid: StoredStanding],
        fullText: FullTextCondition, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> [RoomNid: CoverageCounts] {
        var deltas: [RoomNid: CoverageCounts] = [:]
        for event in events {
            let old = standings[event] ?? .none
            try IndexTransition(event: event, container: roomNid, old: old, fullText: fullText).apply(
                .notCounted, decision: .deferred(.retry), receiveLimit: ServerInstant(milliseconds: 0), deltas: &deltas, in: &txn)
        }
        return deltas
    }
}

/// Reads whether `search_doc` exists.
private enum OldIndexTablesQuery: StoreQuery, SearchStatement {
    /// The document table.
    case document

    /// No parameters.
    typealias Bindings = NoBindings
    /// A hit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM sqlite_schema WHERE type = 'table' AND name = 'search_doc'" }
}

/// The connection's running count of changed rows, which tells whether a merge step wrote anything.
private enum SearchChangesQuery: StoreQuery, SearchStatement {
    /// Now.
    case total

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT total_changes()" }
}
