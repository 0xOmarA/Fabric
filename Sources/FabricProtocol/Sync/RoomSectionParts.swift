package import FabricCore
package import FabricJSON

/// The events of a room state array: inline, or partitioned and delivered in parts.
package enum StateArray: Sendable, Equatable {
    /// Every event, decoded per item; each must be a state event of the container room.
    case inline([Decoded<TimelineEvent>])
    /// Too large for one part: read through `JSONStreamReader.parts(of:)` as `RoomStatePartView`s.
    case partitioned(PartitionedArray)

    /// The array `<key>.events` of a room object; `nil` when `key` is absent.
    static func read(_ key: JSONKey, of room: JSONView, room id: RoomId, partitioned: PartitionedArrays) throws(JSONDecodingError) -> StateArray? {
        guard let container = room[key] else {
            return nil
        }
        if let array = partitioned.array(at: [key, "events"]) {
            return .partitioned(array)
        }
        return .inline(try EventList.elements(of: container, at: key).map { StateEvents.decode($0, room: id) })
    }
}

/// The events of a stripped state array (`invite_state`, `knock_state`).
package enum StrippedStateArray: Sendable, Equatable {
    /// Every event, decoded per item.
    case inline([Decoded<StrippedStateEvent>])
    /// Too large for one part: delivered as `RoomStatePartView`s.
    case partitioned(PartitionedArray)

    /// The array `<key>.events` of a room object; absent means no stripped state.
    static func read(_ key: JSONKey, of room: JSONView, partitioned: PartitionedArrays) throws(JSONDecodingError) -> StrippedStateArray {
        if let array = partitioned.array(at: [key, "events"]) {
            return .partitioned(array)
        }
        guard let container = room[key] else {
            return .inline([])
        }
        return .inline(try EventList.elements(of: container, at: key).map { Decoded<StrippedStateEvent>.decode(from: $0) })
    }
}

/// A room's `timeline`.
package struct TimelineView: Sendable, Equatable {
    /// `events`, oldest first, decoded per item.
    package let events: [Decoded<TimelineEvent>]
    /// `limited` as sent: a hint, never proof of a gap or of its absence (DC 7.3).
    package let limited: LimitedFlag
    /// `prev_batch`.
    package let prevBatch: HintField<PaginationToken>

    /// The `timeline` of a room object; an absent timeline has no events and no flags.
    static func read(of room: JSONView, room id: RoomId) throws(JSONDecodingError) -> TimelineView {
        guard let timeline = room["timeline"] else {
            return TimelineView(events: [], limited: .absent, prevBatch: .absent)
        }
        let events = try EventList.elements(of: timeline, at: "timeline").map { TimelineEvent.decode($0, room: .container(id)) }
        let flag: Bool?
        do {
            flag = try timeline.decodeIfPresent(Bool.self, at: "limited")
        } catch {
            throw error.prefixed(with: .key("timeline"))
        }
        let limited: LimitedFlag =
            switch flag {
            case .some(true): .limited
            case .some(false): .notLimited
            case .none: .absent
            }
        return TimelineView(events: events, limited: limited, prevBatch: HintField.read("prev_batch", of: timeline))
    }
}

/// The `limited` field of a timeline as the server sent it (DC 6.4).
package enum LimitedFlag: Sendable, Equatable {
    /// `limited: true`.
    case limited
    /// `limited: false`.
    case notLimited
    /// The field was absent.
    case absent
}

/// A state array the stream reader left out of its room's view because it exceeds the part budget.
package struct PartitionedArray: Sendable, Equatable {
    /// The indexed array, for `JSONStreamReader.parts(of:)`.
    package let array: IndexedArray
    /// The number of events in the array.
    package var count: Int { array.count }

    /// Arrays are equal when they cover the same bytes of the body.
    package static func == (lhs: PartitionedArray, rhs: PartitionedArray) -> Bool {
        lhs.array.path == rhs.array.path && lhs.array.range == rhs.array.range
    }
}

/// The partitioned arrays of one room member, by path.
struct PartitionedArrays {
    /// The arrays.
    private let arrays: [IndexedArray]

    /// The partitioned arrays of a member.
    init(_ arrays: [IndexedArray]) {
        self.arrays = arrays
    }

    /// The partitioned array at `path`, if that array was partitioned.
    func array(at path: [JSONKey]) -> PartitionedArray? {
        arrays.first { $0.path == path }.map(PartitionedArray.init(array:))
    }
}

/// Reading `{"events": [...]}` containers.
enum EventList {
    /// The `events` elements of `container`; absent `events` is empty.
    static func elements(of container: JSONView, at key: JSONKey) throws(JSONDecodingError) -> [JSONView] {
        guard container.kind == .object else {
            throw JSONDecodingError(path: [.key(key)], failure: .typeMismatch(expected: .object, found: container.kind))
        }
        guard let events = container["events"] else {
            return []
        }
        do {
            return try events.elements()
        } catch {
            throw error.prefixed(with: .key("events")).prefixed(with: .key(key))
        }
    }

    /// The events of the container `key` of `object` decoded per item; absent containers are empty.
    static func read<Event: JSONDecodable>(_ key: JSONKey, of object: JSONView) throws(JSONDecodingError) -> [Decoded<Event>] {
        guard let container = object[key] else {
            return []
        }
        return try elements(of: container, at: key).map { Decoded<Event>.decode(from: $0) }
    }
}

/// Decoding of state block events.
enum StateEvents {
    /// One state event of `room`: a room event of the container that must carry a `state_key`.
    static func decode(_ view: JSONView, room: RoomId) -> Decoded<TimelineEvent> {
        let decoded = TimelineEvent.decode(view, room: .container(room))
        guard case .valid(let event, let raw) = decoded, case .message = event.category else {
            return decoded
        }
        return .malformed(raw, JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.stateEventWithoutStateKey"))))
    }
}
