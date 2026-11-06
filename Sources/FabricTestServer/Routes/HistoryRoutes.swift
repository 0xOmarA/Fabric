import FabricCore
import FabricJSON

/// A room's history and its read receipts, as tuwunel serves them, so a client's gap fills and the receipts of the
/// user's other devices run on the in-process server (docs/TESTING.md 2, "Servers"; DC 7.4, 10.2; PN 1.7.7).
///
/// - `GET /rooms/{roomId}/messages` pages through the room's events from a token: `dir=b` (the default here) from
///   `from` towards the room's creation, newest first, and `dir=f` the other way, oldest first, at most `limit` (10 when
///   absent, as tuwunel's default) and never past `to`. A token is a stream position (`m<position>`, the model's
///   `next_batch` and `prev_batch`): backwards from `m<p>` begins at the event written at or before `p`, which is what a
///   `prev_batch` names (the position of the event just before a capped timeline window); forwards from `m<p>` at the
///   first event after `p`. `start` is `from`, and `end` the token the next page begins from, left out once no event is
///   left in that direction, as the spec has it. Without `from`, a backwards page begins at the newest event. A joined
///   member, and anyone the room's history visibility lets read its state (`RoomRecord.maySeeState(_:)`), reads every
///   event, as a `shared` room (the model's default) shows a former or later member its whole history; anyone else gets
///   403 `M_FORBIDDEN`. `state` (the lazy-loaded members tuwunel adds) is not given; a client reads members from the room's
///   state it already holds.
/// - `POST /rooms/{roomId}/receipt/{receiptType}/{eventId}` records the user's receipt of that type, unthreaded, at
///   the server's clock, replacing the user's earlier one of the type, at a new stream position, so the next
///   incremental `/sync` of every member gives the room's `m.receipt` ephemeral event with the receipts written after
///   its `since` (an initial `/sync` every current one), as tuwunel does. Only a joined user sends one, of an event
///   the room holds: 403 `M_FORBIDDEN` otherwise.
extension ModelState {
    /// `GET /rooms/{roomId}/messages`.
    func messages(_ room: String, _ request: ModelRequest, by device: DeviceRef) throws(ModelRefusal) -> ServerResponse {
        guard let record = rooms[room], record.maySeeState(device.user) else {
            throw .forbidden("You don't have permission to view this room.")
        }
        let limit = max(request.query("limit").flatMap { Int($0) } ?? 10, 1)
        let to = request.query("to").flatMap(Self.position(of:))
        let from = request.query("from")
        let backwards = request.query("dir") != "f"
        var page: [EventRecord] = []
        var next: Int?
        if backwards {
            let start = from.flatMap(Self.position(of:)) ?? Int.max
            let older = record.events.filter { event in event.position <= start && to.map { event.position > $0 } ?? true }
            page = Array(older.suffix(limit).reversed())
            if older.count > limit, let oldest = page.last {
                next = oldest.position &- 1
            }
        } else {
            let start = from.flatMap(Self.position(of:)) ?? 0
            let newer = record.events.filter { event in event.position > start && to.map { event.position <= $0 } ?? true }
            page = Array(newer.prefix(limit))
            if newer.count > limit, let newest = page.last {
                next = newest.position
            }
        }
        var members = [
            ModelMember("chunk", .array(page.map { $0.clientEvent(for: device.user, in: room) })),
            ModelMember("start", .string(from ?? "m\(position)")),
        ]
        if let next {
            members.append(ModelMember("end", .string("m\(next)")))
        }
        return .ok(.members(members))
    }

    /// `POST /rooms/{roomId}/receipt/{receiptType}/{eventId}`.
    mutating func receipt(
        _ room: String, type: String, eventId: String, by device: DeviceRef, now: ServerInstant
    ) throws(ModelRefusal) -> ServerResponse {
        guard let record = rooms[room], record.membership(of: device.user) == "join" else {
            throw .forbidden("You are not joined to this room.")
        }
        guard record.events.contains(where: { $0.eventId == eventId }) else {
            throw .forbidden("The receipt's event is not in this room.")
        }
        receipts.removeAll { $0.room == room && $0.user == device.user && $0.type == type }
        receipts.append(
            ReceiptRecord(room: room, user: device.user, type: type, eventId: eventId, timestamp: now.milliseconds, position: nextPosition()))
        return .ok(.members([]))
    }

    /// The `ephemeral` member of `room`'s joined section for `user` with the receipts written after `since` (every
    /// current one for an initial `/sync`), a private one only to its own user; `nil` when there is none.
    func ephemeral(of room: String, after since: Int?, for user: String) -> ModelMember? {
        let written = receipts.filter { receipt in
            receipt.room == room && receipt.position > (since ?? 0) && (receipt.type != "m.read.private" || receipt.user == user)
        }
        guard !written.isEmpty else {
            return nil
        }
        var order: [String] = []
        var byEvent: [String: [ReceiptRecord]] = [:]
        for receipt in written {
            if byEvent[receipt.eventId] == nil {
                order.append(receipt.eventId)
            }
            byEvent[receipt.eventId, default: []].append(receipt)
        }
        let content: [ModelMember] = order.map { event in
            let receipts = byEvent[event] ?? []
            var types: [String] = []
            for receipt in receipts where !types.contains(receipt.type) {
                types.append(receipt.type)
            }
            return ModelMember(
                event,
                .members(
                    types.map { type in
                        ModelMember(
                            type,
                            .members(
                                receipts.filter { $0.type == type }.map { receipt in
                                    ModelMember(receipt.user, .members([ModelMember("ts", .number(JSONNumber(receipt.timestamp)))]))
                                }))
                    }))
        }
        let event: JSONValue = .members([ModelMember("content", .members(content)), ModelMember("type", "m.receipt")])
        return ModelMember("ephemeral", .members([ModelMember("events", .array([event]))]))
    }
}

/// One user's latest receipt of one type in a room.
struct ReceiptRecord {
    /// The room ID text.
    let room: String
    /// The user ID text.
    let user: String
    /// `m.read` or `m.read.private`.
    let type: String
    /// The event it marks.
    let eventId: String
    /// The server's wall clock when it was written, in milliseconds.
    let timestamp: Int64
    /// The stream position it was written at.
    let position: Int
}
