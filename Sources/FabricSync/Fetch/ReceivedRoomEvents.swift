package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// The events of one response outside the stream (`/messages`, `/context`, `/relations`, `/event`,
/// `/threads`), sorted into what a merge can place (DC 7.3, 8.8).
///
/// A response may name events of another room (a broken or hostile server) and may repeat an event; neither can
/// be placed in this room's order, so they are left out and counted, never thrown (C47). Malformed items are
/// left out the same way: without a valid envelope an event has no identity a timeline slot could hold, and
/// the server still has it, so a later valid copy is placed normally. Events are kept in server order, oldest
/// first, whatever the wire order of the endpoint.
///
/// ```swift
/// let sorted = ReceivedRoomEvents(page.chunk, room: room, wireOrder: .newestFirst, arrival: .pagination)
/// let batch = try sorted.batch(edges: .page)
/// ```
package struct ReceivedRoomEvents: Sendable, Equatable {
    /// The room the request was for.
    package let room: RoomId
    /// The placeable events, oldest first.
    package let events: [BatchEvent]
    /// The decoded envelopes of `events`, in the same order, for the follow-up writes (bundles, members).
    package let envelopes: [TimelineEvent]
    /// How these events reach the store.
    package let arrival: Arrival
    /// Items left out: malformed, of another room, or repeated.
    package let skipped: Int

    /// Sorts `received`, delivered in `wireOrder`, for `room`.
    package init(_ received: [ReceivedEvent], room: RoomId, wireOrder: WireOrder, arrival: Arrival) {
        let ordered: [ReceivedEvent] =
            switch wireOrder {
            case .oldestFirst: received
            case .newestFirst: received.reversed()
            }
        let kept = ordered.reduce(into: KeptEvents()) { kept, item in
            guard case .valid(let event, let raw) = item.event, event.room == room, kept.seen.insert(event.eventId).inserted else {
                kept.skipped += 1
                return
            }
            kept.events.append(BatchEvent(event, raw: raw.bytes))
            kept.envelopes.append(event)
        }
        self.room = room
        self.arrival = arrival
        events = kept.events
        envelopes = kept.envelopes
        skipped = kept.skipped
    }

    /// The events as a batch with `edges`; the initializer already removed repeats, so this never fails in
    /// practice and a failure is a Fabric bug.
    package func batch(edges: BatchEdges) throws(StoreFailure) -> ServerOrderedBatch {
        do {
            return try ServerOrderedBatch(room: room, events: events, arrival: arrival, edges: edges)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a sorted response repeated an event"))
        }
    }

    /// The event IDs, oldest first.
    package var ids: [EventId] {
        events.map(\.id)
    }
}

/// The order an endpoint lists its events in.
package enum WireOrder: Sendable, Hashable {
    /// Oldest first: `/messages?dir=f`, `/context` `events_after`.
    case oldestFirst
    /// Newest first: `/messages?dir=b`, `/relations?dir=b`, `/context` `events_before`.
    case newestFirst
}

/// The running result of sorting a response.
private struct KeptEvents {
    /// The kept events.
    var events: [BatchEvent] = []
    /// Their envelopes.
    var envelopes: [TimelineEvent] = []
    /// The IDs kept so far.
    var seen: Set<EventId> = []
    /// Items left out.
    var skipped = 0
}
