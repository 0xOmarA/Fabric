internal import FabricCore
package import FabricStore

package enum SearchCompaction {
    package static func eventsForgotten(
        _ events: [EventNid], roomNid: RoomNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        var deltas: [RoomNid: CoverageCounts] = [:]
        for event in events {
            let old = try StoredStanding.read(event, in: txn)
            try IndexTransition(event: event, container: roomNid, old: old).apply(
                .notCounted, decision: .deferred(.retry), receiveLimit: ServerInstant(milliseconds: 0), deltas: &deltas, in: &txn)
        }
        try CoverageUpdate.apply(deltas.filter { !$0.value.isZero }, reachRooms: [roomNid], in: &txn)
    }
}
