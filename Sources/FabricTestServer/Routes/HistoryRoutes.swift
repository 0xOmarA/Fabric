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
///   first event after `p`. `start` is `from`, and `end` the token the next page begins from whenever the page holds an
///   event, also the one that reaches the room's creation, as tuwunel gives it (the spec leaves it out there): only
///   the empty page past the end has none. Without `from`, a backwards page begins at the newest event. A joined
///   member, and anyone the room's history visibility lets read its state (`RoomRecord.maySeeState(_:)`), reads every
///   event, as a `shared` room (the model's default) shows a former or later member its whole history; anyone else gets
///   403 `M_FORBIDDEN`. `state` (the lazy-loaded members tuwunel adds) is not given; a client reads members from the room's
///   state it already holds.
/// - `GET /rooms/{roomId}/context/{eventId}` gives an event with the events around it in the same tokens
///   (`context(_:eventId:_:by:)`).
/// - `POST /rooms/{roomId}/receipt/{receiptType}/{eventId}` records the user's receipt of that type and thread (the
///   body's `thread_id`, absent for an unthreaded one) at the server's clock, replacing the user's earlier one of the
///   type and thread (spec: a threaded receipt is kept apart from the unthreaded one and from other threads'), at a
///   new stream position, so the next
///   incremental `/sync` of every member gives the room's `m.receipt` ephemeral event with the receipts written after
///   its `since` (an initial `/sync` every current one), as tuwunel does. tuwunel answers 200 whoever sends it and
///   whatever event it names (it checks neither the sender's membership nor that the room holds the event), and so
///   does the model; a receipt for a room the model does not hold is answered and recorded nowhere.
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
            if let oldest = page.last {
                next = oldest.position &- 1
            }
        } else {
            let start = from.flatMap(Self.position(of:)) ?? 0
            let newer = record.events.filter { event in event.position > start && to.map { event.position <= $0 } ?? true }
            page = Array(newer.prefix(limit))
            if let newest = page.last {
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

    /// `GET /rooms/{roomId}/context/{eventId}`: the event with up to half of `limit` (10 when absent, as tuwunel's
    /// default) of the events before it, newest first, and the rest after it, oldest first, in the tokens of
    /// `messages`: `start` pages backwards from just before the oldest event given, `end` forwards from the newest. An
    /// event the room does not hold is 404 `M_NOT_FOUND`; who may read is as for `/messages`. `state` is not given.
    func context(_ room: String, eventId: String, _ request: ModelRequest, by device: DeviceRef) throws(ModelRefusal) -> ServerResponse {
        guard let record = rooms[room], record.maySeeState(device.user) else {
            throw .forbidden("You don't have permission to view this room.")
        }
        guard let index = record.events.firstIndex(where: { $0.eventId == eventId }) else {
            return .matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Event not found.")
        }
        let limit = max(request.query("limit").flatMap { Int($0) } ?? 10, 0)
        let beforeCount = limit / 2
        let before = Array(record.events[max(index - beforeCount, 0)..<index])
        let after = Array(record.events[(index + 1)...].prefix(limit - before.count))
        let oldest = before.first ?? record.events[index]
        let newest = after.last ?? record.events[index]
        return .ok(
            .members([
                ModelMember("event", record.events[index].clientEvent(for: device.user, in: room)),
                ModelMember("events_before", .array(before.reversed().map { $0.clientEvent(for: device.user, in: room) })),
                ModelMember("events_after", .array(after.map { $0.clientEvent(for: device.user, in: room) })),
                ModelMember("start", .string("m\(oldest.position &- 1)")), ModelMember("end", .string("m\(newest.position)")),
            ]))
    }

    /// `POST /rooms/{roomId}/receipt/{receiptType}/{eventId}`, of the thread `thread` (the body's `thread_id`, absent
    /// for an unthreaded receipt).
    mutating func receipt(_ room: String, type: String, eventId: String, thread: String?, by device: DeviceRef, now: ServerInstant)
        -> ServerResponse
    {
        guard rooms[room] != nil else {
            return .ok(.members([]))
        }
        receipts.removeAll { $0.room == room && $0.user == device.user && $0.type == type && $0.thread == thread }
        receipts.append(
            ReceiptRecord(
                room: room, user: device.user, type: type, thread: thread, eventId: eventId, timestamp: now.milliseconds,
                position: nextPosition()))
        return .ok(.members([]))
    }

    /// The `ephemeral` member of `room`'s joined section for `user`: the `m.receipt` event with the receipts written
    /// after `since` (every current one for an initial `/sync`), a private one only to its own user, then the `m.typing`
    /// event when the room's typing changed after `since` (`typingEvent(of:after:)`), in tuwunel's order; `nil` when
    /// there is neither.
    func ephemeral(of room: String, after since: Int?, for user: String) -> ModelMember? {
        let events = [receiptEvent(of: room, after: since, for: user), typingEvent(of: room, after: since)].compactMap { $0 }
        guard !events.isEmpty else {
            return nil
        }
        return ModelMember("ephemeral", .members([ModelMember("events", .array(events))]))
    }

    /// The `m.receipt` event of `room` for `user` with the receipts written after `since`; `nil` when there is none.
    private func receiptEvent(of room: String, after since: Int?, for user: String) -> JSONValue? {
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
                                    ModelMember(receipt.user, .members(receipt.wireMembers))
                                }))
                    }))
        }
        return .members([ModelMember("content", .members(content)), ModelMember("type", "m.receipt")])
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
    /// The thread's root event ID text (`thread_id`; `main` for the main timeline), absent for an unthreaded receipt.
    let thread: String?
    /// The event it marks.
    let eventId: String
    /// The server's wall clock when it was written, in milliseconds.
    let timestamp: Int64
    /// The stream position it was written at.
    let position: Int

    /// Its members in the `m.receipt` content under its user: `ts`, and `thread_id` for a threaded one.
    var wireMembers: [ModelMember] {
        var members = [ModelMember("ts", .number(JSONNumber(timestamp)))]
        if let thread {
            members.append(ModelMember("thread_id", .string(thread)))
        }
        return members
    }
}
