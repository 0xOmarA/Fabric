package import FabricCore
package import FabricJSON
package import FabricStore

/// The newest event of one room state key that the account's store holds (CR-W12-100), read from the stored events
/// rather than from the room's state: what a timeline brought, whether or not the room's state took it. A server that
/// computes `state_after` from a state older than the timeline it sends (seen from tuwunel 1.9.3 under load) still
/// sends the event, but the room's state may never take it, so a follower of a write it made reads the write's echo
/// here.
///
/// ```swift
/// let baseline = try StateEchoes.newest("m.room.power_levels", stateKey: "", of: room, in: snapshot)?.event
/// ```
package enum StateEchoes {
    /// The newest stored event of `type` and `stateKey` in `room`, nil when the store holds none.
    package static func newest(_ type: String, stateKey: String, of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> StateEcho?
    {
        guard case .interned(let nid) = try snapshot.lookup(room), let row = try snapshot.query(NewestStateEventQuery.byKey, Parameters(nid, type, stateKey)).first
        else {
            return nil
        }
        let content: JSONObject
        do {
            guard let view = try RawJSON(bytes: row.raw).document().root["content"] else {
                return StateEcho(event: row.event, content: JSONObject())
            }
            content = (try? JSONObject(json: view)) ?? JSONObject()
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON))
        }
        return StateEcho(event: row.event, content: content)
    }
}

/// One stored state event: its position among the store's events and its content.
package struct StateEcho: Sendable, Equatable {
    /// The event's NID, which grows with each event the store takes.
    package let event: Int64
    /// The event's content; empty when it has none or it is not an object.
    package let content: JSONObject

    /// An echo of its parts.
    package init(event: Int64, content: JSONObject) {
        self.event = event
        self.content = content
    }
}

/// The newest stored event of one type and state key in a room.
private enum NewestStateEventQuery: StoreQuery {
    /// By room, type and state key.
    case byKey

    /// The room, the type and the state key.
    typealias Bindings = Parameters<RoomNid, String, String>
    /// The event.
    typealias Row = NewestStateEventRow

    /// The SQL.
    var sql: StaticString { "SELECT event_nid, raw FROM event WHERE room_nid = ? AND type = ? AND state_key = ? ORDER BY event_nid DESC LIMIT 1" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// One row of `NewestStateEventQuery`.
private struct NewestStateEventRow: Sendable, SQLRowDecodable {
    /// The event's NID.
    let event: Int64
    /// The event's stored bytes.
    let raw: [UInt8]

    /// Decodes `event_nid, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.int64(0)
        raw = try row.blob(1)
    }
}
