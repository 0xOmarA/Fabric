internal import FabricCore
internal import FabricJSON
package import FabricProtocol

/// The delta a structurally defective room section is quarantined with (DC 6.9 "Residue", backbone 2.7; attack
/// R3-INTEGRITY-03).
///
/// A section the normaliser cannot read as a whole (a `timeline` that is not an object, say) still carries the
/// residue the server never sends again: the user's own receipts in `ephemeral`, the room's `account_data` with
/// `m.fully_read`, and an invite's or knock's stripped state. Its timeline is treated as not delivered, like
/// every quarantined delta's, so the delta has no events and no state; but each residue part is salvaged on its
/// own from the section's bytes, so a defect in one part never discards another. Without this, a quarantined
/// section's `m.read` was lost and the quarantine gap's fill presented every message the user had already read
/// on another device.
///
/// A part that is itself defective, or bytes that are not one JSON object, salvage nothing for that part: the
/// value is lost, never guessed.
///
/// ```swift
/// case .malformed(let malformed):
///     try quarantine.write(QuarantinedDelta(delta: malformed.quarantinedDelta, failure: failure, raw: sealed, stream: edges, batch: kind), ...)
/// ```
extension MalformedRoom {
    /// The room's delta with no timeline and no state, holding the residue its section's bytes still yield.
    package var quarantinedDelta: RoomDelta {
        let parts = SalvagedParts(raw)
        let section: MembershipSection =
            switch group {
            case .join: .join
            case .leave: .leave
            case .invite: .invite(StrippedRoomState(events: parts.events(at: "invite_state", StrippedStateEvent.self)))
            case .knock: .knock(StrippedRoomState(events: parts.events(at: "knock_state", StrippedStateEvent.self)))
            }
        let receipts: [Decoded<ReceiptEntry>] =
            switch group {
            case .join: RoomEphemeral(parts.events(at: "ephemeral", EphemeralEvent.self)).receipts
            case .leave, .invite, .knock: []
            }
        let accountData: [Decoded<AccountDataEvent>] =
            switch group {
            case .join, .leave: parts.events(at: "account_data", AccountDataEvent.self)
            case .invite, .knock: []
            }
        return RoomDelta(
            room: room, section: section, state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .limited, prevBatch: nil, requestedLimit: limit), receipts: receipts,
            accountData: accountData, hints: .none)
    }
}

/// A defective section's bytes read once, for salvaging its `{"events": [...]}` containers one at a time.
private struct SalvagedParts {
    /// The section's parsed bytes; absent when they do not parse.
    private let document: JSONDocument?

    /// Parses `raw`; bytes that do not parse salvage nothing.
    init(_ raw: RawJSON) {
        document = try? raw.document()
    }

    /// The events of the container `key`, each decoded on its own; empty when the container is absent or is not
    /// `{"events": [...]}`.
    func events<Event: JSONDecodable>(at key: JSONKey, _ type: Event.Type) -> [Decoded<Event>] {
        guard let view = document?.root, view.kind == .object, let container = view[key], container.kind == .object,
            let events = container["events"], let decoded = try? events.decodeEach(type)
        else {
            return []
        }
        return decoded
    }
}
