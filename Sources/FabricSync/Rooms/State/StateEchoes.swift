package import FabricCore
package import FabricJSON
package import FabricStore

/// The echo of a state write the account made (CR-W12-100): the newest event of one room state key that a sync response
/// delivered after the write was recorded, read from the stored events rather than from the room's state. A server that
/// computes `state_after` from a state older than the timeline it sends (seen from tuwunel 1.9.3 under load) still sends
/// the event, but the room's state may never take it, so a follower of the write reads its echo here.
///
/// Only events that an incremental sync response brought (`Arrival.liveSync`, `Arrival.catchUpSync`) and that a commit
/// after `bound` first stored count. Event NIDs are handed out when an event ID is first seen, so an older event of the
/// key that pagination, `/context`, a fetch by ID, a server search, a notification gap fill or a skeleton's timeline
/// stores later may get a newer NID than the event stored before the write, or than the write's echo; it never shows
/// the room's state after the write, and an unblock that read such an event (one from before the block) would look done
/// while it is still queued. Among the events that count, the one the latest commit stored wins, and within one commit
/// the one stored last.
///
/// ```swift
/// let bound = try await readers.read { _ throws(StoreFailure) in }.version.commitSeq
/// // ... record the write, then at each commit:
/// let echo = try StateEchoes.newest("m.room.power_levels", stateKey: "", of: room, syncedAfter: bound, in: snapshot)
/// ```
package enum StateEchoes {
    /// The content of the newest event of `type` and `stateKey` in `room` that sync delivered and a commit after `bound`
    /// first stored; empty when the event has no content object; nil when the store holds no such event.
    package static func newest(_ type: String, stateKey: String, of room: RoomId, syncedAfter bound: CommitSeq, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> JSONObject?
    {
        guard case .interned(let nid) = try snapshot.lookup(room),
            let raw = try snapshot.query(SyncedStateEventQuery.newestAfter, Parameters(nid, type, stateKey, bound, Arrival.liveSync, Arrival.catchUpSync))
                .first
        else {
            return nil
        }
        do {
            guard let view = try RawJSON(bytes: raw).document().root["content"] else {
                return JSONObject()
            }
            return (try? JSONObject(json: view)) ?? JSONObject()
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON))
        }
    }
}

/// The newest event of one type and state key in a room that a sync response delivered after a commit.
private enum SyncedStateEventQuery: StoreQuery {
    /// By room, type and state key, after a commit, of the two sync arrivals.
    case newestAfter

    /// The room, the type, the state key, the commit the event must have been stored after, and the two arrivals.
    typealias Bindings = Parameters<RoomNid, String, String, CommitSeq, Arrival, Arrival>
    /// The event's stored bytes.
    typealias Row = [UInt8]

    /// The SQL: `first_arrival` and `first_commit` are written once, by the transaction that first stores the event.
    var sql: StaticString {
        """
        SELECT raw FROM event
        WHERE room_nid = ?1 AND type = ?2 AND state_key = ?3 AND first_commit > ?4 AND first_arrival IN (?5, ?6)
        ORDER BY first_commit DESC, event_nid DESC LIMIT 1
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}
