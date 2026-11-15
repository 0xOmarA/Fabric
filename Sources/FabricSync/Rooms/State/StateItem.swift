package import FabricCore
package import FabricJSON
package import FabricProtocol
internal import FabricStore

/// One state event as the state writer stores it: its key, its envelope fields and whether its content can be
/// read at all (DC 6.6 "decoded per item; malformed still has type and state_key or is skipped").
///
/// A valid envelope keeps its content view, which the room version's rules validate; a malformed envelope
/// whose identifying fields still read (event ID, type, state key, sender, timestamp, and no foreign
/// `room_id`) updates its key as invalid, so the state map keeps the server's keys (backbone 8.2, C47). An
/// event that cannot be identified is skipped and counted.
///
/// ```swift
/// switch StateItem.reading(decoded, room: room) {
/// case .item(let item): try writer.write(item, ...)
/// case .skipped(let reason): skipped.append(reason)
/// }
/// ```
package struct StateItem: Sendable, Equatable {
    /// The event ID.
    package let eventId: EventId
    /// The event type.
    package let type: EventType
    /// The state key.
    package let stateKey: StateKey
    /// The sender.
    package let sender: UserId
    /// `origin_server_ts` (stored for display only, Law 14).
    package let originServerTimestamp: ServerInstant
    /// The content, when the envelope decoded.
    package let content: StateItemContent
    /// The bytes stored in `event.raw`.
    package let raw: RawJSON

    /// The largest event the store keeps verbatim (`event.raw_size`, DC 6.4 "Size").
    static let maximumRawSize = 1_048_576

    /// The state item of one decoded event of `room`, or why it is skipped.
    package static func reading(_ decoded: Decoded<TimelineEvent>, room: RoomId) -> StateItemReading {
        switch decoded {
        case .valid(let event, let raw):
            guard case .state(let key) = event.category else {
                return .skipped(.notAStateEvent)
            }
            return .item(
                StateItem(
                    eventId: event.eventId, type: event.type, stateKey: key, sender: event.sender,
                    originServerTimestamp: event.originServerTimestamp, content: .decoded(event.content.view), raw: raw
                ).bounded())
        case .unrecognized(let raw), .malformed(let raw, _):
            return recovered(raw, room: room)
        }
    }

    /// Whether the event is `m.room.member`.
    var isMember: Bool { type.rawValue == StateTypes.member }

    /// The outcome stored in `event.decode`.
    var decodeOutcome: DecodeOutcome {
        switch content {
        case .decoded: .valid
        case .unreadable: .malformed
        }
    }

    /// The item with oversized bytes replaced by a placeholder whose content reads as invalid, so one huge
    /// event can never fail its room's savepoint on the size check.
    private func bounded() -> StateItem {
        guard raw.bytes.count > Self.maximumRawSize else {
            return self
        }
        return StateItem(
            eventId: eventId, type: type, stateKey: stateKey, sender: sender, originServerTimestamp: originServerTimestamp,
            content: .unreadable, raw: RawJSON(bytes: Array("{}".utf8)))
    }

    /// The identifying fields of a malformed envelope, when they still read.
    private static func recovered(_ raw: RawJSON, room: RoomId) -> StateItemReading {
        guard let root = try? raw.document().root, root.kind == .object else {
            return .skipped(.envelopeUnreadable)
        }
        if let own = try? root.decodeIfPresent(RoomId.self, at: "room_id"), own != room {
            return .skipped(.foreignRoom)
        }
        guard let eventId = try? root.decode(EventId.self, at: "event_id"), let type = try? root.decode(EventType.self, at: "type"),
            let stateKey = try? root.decode(StateKey.self, at: "state_key"), let sender = try? root.decode(UserId.self, at: "sender"),
            let timestamp = (try? root.decode(Int64.self, at: "origin_server_ts")).map(WireNumber.pinnedInstant)?.milliseconds
        else {
            return .skipped(.envelopeUnreadable)
        }
        return .item(
            StateItem(
                eventId: eventId, type: type, stateKey: stateKey, sender: sender,
                originServerTimestamp: ServerInstant(milliseconds: timestamp), content: .unreadable, raw: raw
            ).bounded())
    }
}

/// The content of a state item.
package enum StateItemContent: Sendable, Equatable {
    /// The envelope decoded; the content object's view.
    case decoded(JSONView)
    /// The envelope was malformed or too large: the content reads as invalid.
    case unreadable

    /// Contents are equal when their bytes are.
    package static func == (lhs: StateItemContent, rhs: StateItemContent) -> Bool {
        switch (lhs, rhs) {
        case (.decoded(let left), .decoded(let right)): left.raw == right.raw
        case (.unreadable, .unreadable): true
        case (.decoded, .unreadable), (.unreadable, .decoded): false
        }
    }
}

/// A state item, or why an event was not applied to state.
package enum StateItemReading: Sendable, Equatable {
    /// The item.
    case item(StateItem)
    /// The event was skipped.
    case skipped(StateSkipReason)
}

/// Why an event of a state section was not applied to state.
package enum StateSkipReason: Sendable, Hashable {
    /// The event has no `state_key` (a timeline message).
    case notAStateEvent
    /// The envelope's identifying fields do not read.
    case envelopeUnreadable
    /// The envelope names another room (DC 6.4 "Container room ID").
    case foreignRoom
    /// The event ID was first received in another room (DC 3.1: an event keeps its first container).
    case eventOfAnotherRoom
    /// A stripped state array large enough to be partitioned: invite and knock state is kept only whole.
    case strippedStateInParts
}

/// The state event types the state writer interprets.
enum StateTypes {
    /// `m.room.member`.
    static let member = "m.room.member"
    /// `m.room.encryption`.
    static let encryption = "m.room.encryption"
    /// `m.room.create`.
    static let create = "m.room.create"
    /// `m.room.power_levels`.
    static let powerLevels = "m.room.power_levels"
    /// `m.room.history_visibility`.
    static let historyVisibility = "m.room.history_visibility"
    /// `m.room.join_rules`.
    static let joinRules = "m.room.join_rules"
}
