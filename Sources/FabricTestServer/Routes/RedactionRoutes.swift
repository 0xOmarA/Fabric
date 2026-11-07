import FabricCore
import FabricJSON

/// Redactions, as tuwunel 1.9.3 serves them (`api/client/redact.rs`, `api/client/send.rs`, `user_can_redact`,
/// `redact_pdu`), so a client's Undo Send, a guest's removal and a moderator's removal run on the in-process server
/// (DESIGN.md 5.2 row 4; EI S13).
///
/// - `PUT /rooms/{roomId}/redact/{eventId}/{txnId}` with an optional `reason` writes an `m.room.redaction` whose content
///   holds `redacts` (and the reason) and which carries `redacts` at the top level too, as tuwunel gives it to clients in
///   every room version, and answers its event ID. tuwunel does not read the transaction ID: the same request again
///   writes another redaction, and the redaction's `unsigned` has no `transaction_id`, where the spec makes the
///   transaction idempotent. The model follows tuwunel.
/// - `PUT /rooms/{roomId}/send/m.room.redaction/{txnId}` (how a guest redacts, EI S13) is a send: idempotent per device
///   and carrying `transaction_id` to the sender, its content kept as sent. When the content names `redacts`, tuwunel
///   lifts it to the top level (MSC4169) and the redaction is checked and applied as one through `/redact`; without it
///   the event redacts nothing.
/// - Who may redact: a room the server does not hold is 500 `M_UNKNOWN` (`ModelRefusal.roomNotHeld`, as a send); a
///   sender who is not joined, or whose power is below the level of `m.room.redaction` (`events`, else
///   `events_default`), is 403 `M_FORBIDDEN`, as for any event; an event of another room, `m.room.create` and
///   `m.room.server_acl` are 403 `M_FORBIDDEN`; otherwise a sender whose power reaches `redact` redacts any event, an
///   unknown one too (nothing to redact then), and any other sender only an event it sent itself, else 403
///   `M_FORBIDDEN` (`user_can_redact`). A version 12 room's creators stand above every level (`ModelPower`).
/// - The redacted event keeps what the room version's redaction algorithm keeps (`ModelRoomVersion.redactedContent`)
///   and carries the redaction in `unsigned.redacted_because` wherever it is served from then on (`/sync`, `/messages`,
///   state reads); a redacted state event is the room's state as redacted, so a member event keeps its `membership`.
extension ModelState {
    /// `PUT /rooms/{roomId}/redact/{eventId}/{txnId}`.
    mutating func redact(_ room: String, eventId: String, _ request: ModelRequest, by device: DeviceRef, now: ServerInstant)
        throws(ModelRefusal) -> ServerResponse
    {
        let reason = try request.requireJSON().field("reason")?.textValue
        var content = [ModelMember("redacts", .string(eventId))]
        if let reason {
            content.append(ModelMember("reason", .string(reason)))
        }
        let redaction = try writeRedaction(
            in: room, of: eventId, content: .members(content), by: device.user, transaction: nil, now: now)
        return .ok(.members([ModelMember("event_id", .string(redaction))]))
    }

    /// Writes the `m.room.redaction` `sender` sends in `room` with `content` under `transaction` (a send's; none for
    /// `/redact`, which tuwunel does not deduplicate), redacting `target` when it names one, after the checks both
    /// routes share (tuwunel's `build_and_append_pdu`); returns its event ID.
    mutating func writeRedaction(
        in room: String, of target: String?, content: JSONValue, by sender: String, transaction: EventTransaction?,
        now: ServerInstant
    ) throws(ModelRefusal) -> String {
        guard let record = rooms[room] else {
            throw .roomNotHeld
        }
        guard record.membership(of: sender) == "join" else {
            throw .forbidden("Auth check failed: sender's membership is not `join`")
        }
        guard record.user(sender, reaches: record.level(forMessage: "m.room.redaction")) else {
            throw .forbidden("Auth check failed: sender's power level is too low to send this event")
        }
        guard let eventId = target else {
            return append(
                to: room, sender: sender, type: "m.room.redaction", stateKey: nil, content: content, now: now,
                transaction: transaction)
        }
        let index = record.events.firstIndex { $0.eventId == eventId }
        if index == nil, rooms.contains(where: { $0.key != room && $0.value.events.contains { $0.eventId == eventId } }) {
            throw .forbidden("User cannot redact this event.")
        }
        if let index, ["m.room.create", "m.room.server_acl"].contains(record.events[index].type) {
            throw .forbidden("Redacting \(record.events[index].type) is not safe, forbidding.")
        }
        let own = index.map { record.events[$0].sender == sender } ?? false
        guard own || record.user(sender, reaches: record.redactLevel) else {
            throw .forbidden("User cannot redact this event.")
        }
        let redaction = append(
            to: room, sender: sender, type: "m.room.redaction", stateKey: nil, content: content, now: now,
            transaction: transaction, redacts: eventId)
        if let index, var updated = rooms[room], let written = updated.events.last {
            let event = updated.events[index]
            updated.events[index].redact(
                keeping: record.version.redactedContent(of: event.type, event.content), because: written.clientEvent(for: "", in: room))
            rooms[room] = updated
        }
        return redaction
    }
}
