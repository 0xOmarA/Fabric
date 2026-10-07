internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// A room's sync timeline as the merge places it (DC 6.4 "Item isolation", "Size"; backbone 8.2).
///
/// A valid event becomes a `BatchEvent` with its received bytes; one whose bytes exceed 1 MiB keeps its identity
/// with a placeholder body and `decode = malformed`, so one huge event can never fail its room. A malformed
/// envelope whose identifying fields still read (event ID, sender, type, timestamp, and no foreign `room_id`) is
/// kept inert with its bytes and renders as unsupported; one that cannot be identified has no slot to hold it and
/// is counted. Every malformed item, kept or not, is also counted in `malformed` for the unit's `error` line (PN-S15).
/// Order is the server's; repeats were removed by the normaliser.
struct SyncTimelineEvents {
    /// The events to place, oldest first.
    let events: [BatchEvent]
    /// The valid envelopes among them, for bundles and decryption.
    let envelopes: [TimelineEvent]
    /// Items that could not be identified.
    let skipped: Int
    /// The malformed items among the timeline, kept inert or dropped, by reason.
    let malformed: MalformedTimelineItems

    /// The largest event kept verbatim (DC 6.4 "Size").
    static let maximumRawSize = 1_048_576

    /// The placeable events of `timeline` in `room`.
    init(_ timeline: [Decoded<TimelineEvent>], room: RoomId) {
        var events: [BatchEvent] = []
        var envelopes: [TimelineEvent] = []
        var seen: Set<EventId> = []
        var skipped = 0
        var malformed = MalformedTimelineItems()
        for decoded in timeline {
            let event: BatchEvent?
            switch decoded {
            case .valid(let valid, let raw):
                event = Self.bounded(BatchEvent(valid, raw: raw.bytes))
                if event != nil, raw.bytes.count <= Self.maximumRawSize {
                    envelopes.append(valid)
                }
            case .unrecognized(let raw):
                event = Self.recovered(raw, room: room)
            case .malformed(let raw, let error):
                event = Self.recovered(raw, room: room)
                malformed.record(error.failure, as: event.map { seen.contains($0.id) ? .dropped : .keptInert } ?? .dropped)
            }
            guard let event, seen.insert(event.id).inserted else {
                skipped += 1
                continue
            }
            events.append(event)
        }
        self.events = events
        self.envelopes = envelopes
        self.skipped = skipped
        self.malformed = malformed
    }

    /// The event IDs, in order.
    var ids: [EventId] {
        events.map(\.id)
    }

    /// The event with oversized bytes replaced by a placeholder.
    private static func bounded(_ event: BatchEvent) -> BatchEvent {
        guard event.raw.count > maximumRawSize else {
            return event
        }
        return BatchEvent(
            id: event.id, sender: event.sender, type: event.type, category: event.category, originTimestamp: event.originTimestamp,
            decode: .malformed, raw: Array("{}".utf8))
    }

    /// The identifying fields of a malformed envelope, when they read.
    private static func recovered(_ raw: RawJSON, room: RoomId) -> BatchEvent? {
        guard let root = try? raw.document().root, root.kind == .object else {
            return nil
        }
        if let own = try? root.decodeIfPresent(RoomId.self, at: "room_id"), own != room {
            return nil
        }
        guard let id = try? root.decode(EventId.self, at: "event_id"), let sender = try? root.decode(UserId.self, at: "sender"),
            let type = try? root.decode(EventType.self, at: "type"), let timestamp = try? root.decode(Int64.self, at: "origin_server_ts")
        else {
            return nil
        }
        let category: EventCategory = (try? root.decodeIfPresent(StateKey.self, at: "state_key")).flatMap { $0 }.map(EventCategory.state) ?? .message
        let bytes = raw.bytes.count > maximumRawSize ? Array("{}".utf8) : raw.bytes
        return BatchEvent(
            id: id, sender: sender, type: type, category: category, originTimestamp: ServerInstant(milliseconds: timestamp), decode: .malformed,
            raw: bytes)
    }
}

/// The encrypted events of a timeline, as EI decrypts them (DC 6.4 step 5g).
enum SyncEncryptedEvents {
    /// The stored `m.room.encrypted` events of `room` among `envelopes`, in timeline order.
    static func refs(_ envelopes: [TimelineEvent], room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [EncryptedEventRef] {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return []
        }
        var refs: [EncryptedEventRef] = []
        for event in envelopes {
            guard event.type.rawValue == "m.room.encrypted", let content = try? EncryptedEventContent(json: event.content.view),
                case .interned(let reference) = try txn.lookup(event.eventId), reference.container == roomNid
            else {
                continue
            }
            refs.append(
                EncryptedEventRef(
                    nid: reference.nid, id: event.eventId, sender: event.sender, originServerTimestamp: event.originServerTimestamp, content: content))
        }
        return refs
    }
}

/// The arrival a batch records for its new events (DC 7.6).
extension Arrival {
    /// The arrival of a stream response of `kind`: live within 120 s of continuous observation, catch-up otherwise,
    /// a snapshot for a skeleton.
    init(stream kind: SyncBatchKind) {
        switch kind {
        case .skeleton: self = .snapshot
        case .incremental(.continuous(let span)) where span <= .seconds(120): self = .liveSync
        case .incremental: self = .catchUpSync
        }
    }
}
