internal import FabricCore
package import FabricStore
internal import FabricSync

/// The event a window focused on an event centres (DC 7.5): the event itself, or, when it is an edit, the original it
/// edits (`event_replacements.md`, "Permalinks": a link to an edit shows the original with its newest content).
///
/// The edit is recognised from its cleartext `m.relates_to` as the relations index stored it (`event_relation`), the
/// same reading every edit gets, so an encrypted edit resolves before or without its decryption. The original must be
/// an event of the window's room; an edit of an event of another room is centred as it is. An edit of an event of the
/// room is centred only at its original's placement: while the original is not placed (the store holds the edit but
/// not what it edits), nothing is placed, so the window reads no rows and the model asks DC, which fetches the original
/// (`PaginationDemand.focus`), rather than centring the edit, which renders no row of its own. One step only: the
/// original of an edit is never followed further.
///
/// ```swift
/// let centre = try FocusResolution.centre(of: event, room: roomNid, in: snapshot)
/// ```
nonisolated enum FocusResolution {
    /// The event a window around `event` in `room` centres and where it is placed, or `nil` when it is not placed: for
    /// an edit of an event of the room, when that original is not placed; for any other event, when the event is not.
    static func centre(of event: EventId, room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FocusCentre? {
        guard case .interned(let reference) = try snapshot.lookup(event) else {
            return nil
        }
        if let text = try snapshot.query(FocusEditOriginalQuery.ofEdit, Parameters(reference.nid.value, room.value)).first,
            let original = try? EventId(text)
        {
            guard case .interned(let target) = try snapshot.lookup(original) else {
                return nil
            }
            return try placement(of: target.nid, room: room, in: snapshot).map { FocusCentre(event: original, position: $0) }
        }
        return try placement(of: reference.nid, room: room, in: snapshot).map { FocusCentre(event: event, position: $0) }
    }

    /// Where `event` is placed in a sequence of `room`.
    private static func placement(of event: EventNid, room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FocusPosition? {
        guard let position = try snapshot.query(FocusPositionQuery.ofEventInRoom, Parameters(event.value, room.value)).first, let order = position.order else {
            return nil
        }
        return FocusPosition(sequence: position.sequence, order: order)
    }
}

/// The event a focused window centres, and where it is placed.
nonisolated struct FocusCentre: Sendable {
    /// The event: the one asked for, or the original it edits.
    let event: EventId
    /// Its slot.
    let position: FocusPosition
}

/// A placed event's slot.
nonisolated struct FocusPosition: Sendable {
    /// The sequence.
    let sequence: SequenceID
    /// The key.
    let order: OrderKey
}

/// The original an edit replaces, by the edit's cleartext `m.replace` relation (`event_relation.rel_type` 1), when the
/// original is an event of the room.
nonisolated private enum FocusEditOriginalQuery: StoreQuery {
    /// By the edit's integer (`?1`) and the room's (`?2`).
    case ofEdit

    /// The edit, then the room.
    typealias Bindings = Parameters<Int64, Int64>
    /// The original's ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT er.event_id FROM event_relation AS r JOIN event_ref AS er ON er.event_nid = r.target_nid
        WHERE r.relating_nid = ?1 AND r.rel_type = 1 AND er.room_nid = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs when a focused window reads.
    var heat: StatementHeat { .hot }
}
