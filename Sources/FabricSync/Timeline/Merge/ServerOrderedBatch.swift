package import FabricCore
package import FabricProtocol
package import FabricStore

/// A run of a room's timeline exactly as one server response ordered it, oldest first, the input of every
/// timeline write (DC 7.3): a sync room timeline, a `/messages` page, a `/context` result or a bootstrap chunk.
///
/// The run is contiguous in the server's order, which is what makes a known event inside it evidence: every
/// event of the batch sits directly next to its neighbours in the batch. Event IDs are unique within a batch
/// (the normaliser de-duplicates, DC 6.4); the initializer refuses a batch that repeats one.
///
/// ```swift
/// let batch = try ServerOrderedBatch(
///     room: room, events: events, arrival: .liveSync,
///     edges: .sync(SyncTimelineEdges(timeline: delta.timeline, since: since, epoch: epoch)))
/// ```
package struct ServerOrderedBatch: Sendable, Equatable {
    /// The room the response delivered the events for.
    package let room: RoomId
    /// The events, oldest first.
    package let events: [BatchEvent]
    /// How these events reached the store; written to `event.first_arrival` of events stored here.
    package let arrival: Arrival
    /// The tokens and hints the response carried around the run.
    package let edges: BatchEdges

    /// A batch; a repeated event ID is refused.
    package init(room: RoomId, events: [BatchEvent], arrival: Arrival, edges: BatchEdges) throws(BatchError) {
        var seen = Set<EventId>()
        for event in events where !seen.insert(event.id).inserted {
            throw .repeatedEvent(event.id)
        }
        self.room = room
        self.events = events
        self.arrival = arrival
        self.edges = edges
    }
}

/// One event of a batch with the columns its `event` row stores (DC 3.3).
package struct BatchEvent: Sendable, Equatable {
    /// The event ID.
    package let id: EventId
    /// The sender.
    package let sender: UserId
    /// The outer type (`m.room.encrypted` until EI decrypts).
    package let type: EventType
    /// Message, or state with its key.
    package let category: EventCategory
    /// `origin_server_ts`, for display only (Law 14).
    package let originTimestamp: ServerInstant
    /// How far the envelope decoded.
    package let decode: DecodeOutcome
    /// The exact received bytes (the normaliser replaces bodies over 1 MiB with a placeholder, DC 6.4).
    package let raw: [UInt8]

    /// An event from its columns.
    package init(
        id: EventId, sender: UserId, type: EventType, category: EventCategory, originTimestamp: ServerInstant,
        decode: DecodeOutcome, raw: [UInt8]
    ) {
        self.id = id
        self.sender = sender
        self.type = type
        self.category = category
        self.originTimestamp = originTimestamp
        self.decode = decode
        self.raw = raw
    }

    /// A decoded timeline event with its received bytes.
    package init(_ event: TimelineEvent, raw: [UInt8]) {
        self.init(
            id: event.eventId, sender: event.sender, type: event.type, category: event.category,
            originTimestamp: event.originServerTimestamp, decode: .valid, raw: raw)
    }

    /// Whether this is the room's `m.room.create` event, which starts the room's history.
    var isRoomCreate: Bool {
        switch category {
        case .state(let key): type.rawValue == "m.room.create" && key.rawValue.isEmpty
        case .message: false
        }
    }
}

/// What a response carried around its run, by kind of response; it must match the `MergeSite`.
package enum BatchEdges: Sendable, Equatable {
    /// A sync room timeline, merged at `MergeSite.liveEnd`.
    case sync(SyncTimelineEdges)
    /// A `/messages` page, merged at `MergeSite.gap`; its `end` and `to` travel in `ContinuityEvidence`.
    case page
    /// A `/context` result, merged at `MergeSite.island`.
    case context(ContextEdges)
}

/// The continuity facts of one room's sync timeline (DC 6.4 `TimelineBatch`, 7.3 step 4).
package struct SyncTimelineEdges: Sendable, Equatable {
    /// `limited` as sent: a hint, read only by `ContinuityEvidence.ofSync`, never proof (C21).
    package let limited: LimitedFlag
    /// `prev_batch`, present iff sent.
    package let prevBatch: PaginationToken?
    /// The timeline limit the request asked for.
    package let requestedLimit: TimelineLimit
    /// The request's `since`; absent for a request that starts a stream.
    package let since: SyncToken?
    /// The `continuity_epoch` of the stream the request belongs to (DC 6.8).
    package let epoch: Int64

    /// The edges of a normalised timeline batch of a request.
    package init(timeline: TimelineBatch, since: SyncToken?, epoch: Int64) {
        self.init(
            limited: timeline.limited, prevBatch: timeline.prevBatch, requestedLimit: timeline.requestedLimit,
            since: since, epoch: epoch)
    }

    /// Edges from their parts.
    package init(limited: LimitedFlag, prevBatch: PaginationToken?, requestedLimit: TimelineLimit, since: SyncToken?, epoch: Int64) {
        self.limited = limited
        self.prevBatch = prevBatch
        self.requestedLimit = requestedLimit
        self.since = since
        self.epoch = epoch
    }
}

/// The tokens of a `/context` response (`start` before the first event, `end` after the last).
package struct ContextEdges: Sendable, Equatable {
    /// `start`, present iff sent.
    package let start: PaginationToken?
    /// `end`, present iff sent.
    package let end: PaginationToken?

    /// Edges from their parts.
    package init(start: PaginationToken?, end: PaginationToken?) {
        self.start = start
        self.end = end
    }
}

/// Why a batch was refused.
package enum BatchError: Error, Sendable, Equatable {
    /// The event appears twice; the normaliser removes duplicates before a batch is built (DC 6.4).
    case repeatedEvent(EventId)
}
