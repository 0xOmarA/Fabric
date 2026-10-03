package import FabricCore
package import FabricJSON

/// A room event in the client format: a timeline or state event of one room (spec "Room event format",
/// `ClientEvent` and `ClientEventWithoutRoomID`; DC 6.4).
///
/// The same envelope serves every location that carries room events: sync timelines and state blocks
/// (`ClientEventWithoutRoomID`, the room comes from the container), and `/messages`, `/context`, `/event`
/// and `/relations` (`ClientEvent`, the room is in the envelope). Decoding with a container room enforces
/// DC 6.4's container rule: an event whose own `room_id` differs from its container's is malformed.
///
/// ```swift
/// let events = try timeline.elements().map { TimelineEvent.decode($0, room: .container(room)) }
/// ```
package struct TimelineEvent: Sendable, Equatable {
    /// The event ID.
    package let eventId: EventId
    /// The room the event belongs to.
    package let room: RoomId
    /// The event type.
    package let type: EventType
    /// The sender.
    package let sender: UserId
    /// `origin_server_ts`: the sending server's clock; evidence only, never an ordering key (Law 14).
    package let originServerTimestamp: ServerInstant
    /// Message or state event (`state_key` present).
    package let category: EventCategory
    /// The content object.
    package let content: EventContentView
    /// `unsigned`, server-generated hints.
    package let unsigned: HintField<UnsignedData>
    /// The top-level `redacts` of an `m.room.redaction` event (versions 1 to 10; servers also add it for
    /// later versions when serving); read the target through `redactionTarget(under:)`.
    package let topLevelRedacts: HintField<EventId>

    /// Decodes one event, kept inert with its bytes when malformed (backbone 8.2).
    package static func decode(_ view: JSONView, room: RoomIdSource) -> Decoded<TimelineEvent> {
        do {
            return .valid(try TimelineEvent(json: view, room: room), view.raw)
        } catch {
            return .malformed(view.raw, error)
        }
    }

    /// Decodes an event whose room comes from `room`.
    package init(json view: JSONView, room source: RoomIdSource) throws(JSONDecodingError) {
        eventId = try view.decode(EventId.self, at: "event_id")
        type = try view.decode(EventType.self, at: "type")
        sender = try view.decode(UserId.self, at: "sender")
        originServerTimestamp = ServerInstant(milliseconds: try view.decode(Int64.self, at: "origin_server_ts"))
        content = try view.decode(EventContentView.self, at: "content")
        category = try view.decodeIfPresent(StateKey.self, at: "state_key").map(EventCategory.state) ?? .message
        let own = try view.decodeIfPresent(RoomId.self, at: "room_id")
        switch (source, own) {
        case (.container(let container), .some(let own)) where own != container:
            throw JSONDecodingError(path: [.key("room_id")], failure: .constraint(JSONConstraintViolation(rule: "event.roomIdMismatch")))
        case (.container(let container), _):
            room = container
        case (.envelope, .some(let own)):
            room = own
        case (.envelope, .none):
            throw JSONDecodingError(.missingKey("room_id"))
        }
        unsigned = HintField.read("unsigned", of: view)
        topLevelRedacts = HintField.read("redacts", of: view)
    }

    /// The event an `m.room.redaction` event redacts: read from where the room version puts it, then from
    /// the other place, because servers copy `redacts` both ways when serving (spec v11 "Moving the
    /// `redacts` property").
    package func redactionTarget(under rules: RoomVersionRules) -> RedactionTarget {
        guard type.rawValue == "m.room.redaction" else {
            return .notARedaction
        }
        let inContent = HintField<EventId>.read("redacts", of: content.view).value
        let candidates =
            switch rules.redactsLocation {
            case .content: [inContent, topLevelRedacts.value]
            case .topLevel: [topLevelRedacts.value, inContent]
            }
        return candidates.compactMap(\.self).first.map(RedactionTarget.target) ?? .missing
    }
}

/// Room events decode from envelopes that carry their own `room_id`.
extension TimelineEvent: JSONDecodable {
    /// Decodes a `ClientEvent`, which must carry `room_id`.
    package init(json: JSONView) throws(JSONDecodingError) {
        try self.init(json: json, room: .envelope)
    }
}

/// Where a room event's room ID comes from.
package enum RoomIdSource: Sendable, Equatable {
    /// From the containing section (sync room sections, bundled aggregations); an envelope `room_id`, if
    /// any, must equal it.
    case container(RoomId)
    /// From the envelope's own required `room_id`.
    case envelope
}

/// Whether a room event is a message or a state event.
package enum EventCategory: Sendable, Hashable {
    /// No `state_key`.
    case message
    /// A state event with its key (often the empty string).
    case state(StateKey)
}

/// What an event says about the event it redacts.
package enum RedactionTarget: Sendable, Equatable {
    /// An `m.room.redaction` naming this event.
    case target(EventId)
    /// An `m.room.redaction` without a readable target.
    case missing
    /// Not an `m.room.redaction` event.
    case notARedaction
}
