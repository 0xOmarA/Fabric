package import FabricCore
package import FabricStore

/// Where the timeline's read-marker line goes and where Go > Jump to First Unread lands (PN 5.1, ES 3.2 "Read-marker
/// line"): after the room's `m.fully_read` marker when one is stored and its event is placed in main, otherwise after
/// the effective read position of the main timeline.
///
/// The spec keeps the two apart: the fully read marker is the end of what the user has seen, read from the room's
/// account data, and "if the event does not exist on the user's account data, the fully read marker should be
/// considered to be the user's read receipt location" (read_markers.md). A marker another client moved without a
/// receipt therefore moves the line. Unread counts and PN's ledger keep reading `ReadPosition.effective`, which is
/// receipt-based (DC 11.3): only the line and the jump follow the marker.
///
/// ```swift
/// if case .after(let key) = try ReadMarkerLine.position(room: nid, account: me, in: snapshot) { placeLine(after: key) }
/// ```
package enum ReadMarkerLine {
    /// The line's position in `room` for `account`.
    package static func position(room: RoomNid, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ReadMarkerLinePosition
    {
        if let marker = try snapshot.query(FullyReadQuery.ofRoom, room).first?.resolved {
            return .after(marker, from: .fullyReadMarker)
        }
        switch try ReadPosition.effective(room: room, scope: .main, account: account, in: snapshot) {
        case .at(let position): return .after(position.key, from: .readPosition)
        case .beforeEverything: return .beforeEverything
        }
    }
}

/// Where the read-marker line is.
package enum ReadMarkerLinePosition: Sendable, Equatable {
    /// After the row with the greatest main-sequence key not after this one.
    case after(OrderKey, from: ReadMarkerLineSource)
    /// Nothing is known: every placed event is after it.
    case beforeEverything
}

/// Which position the line follows.
package enum ReadMarkerLineSource: Sendable, Equatable {
    /// The room's resolved `m.fully_read` marker.
    case fullyReadMarker
    /// The effective read position, for a room with no resolved marker.
    case readPosition
}
