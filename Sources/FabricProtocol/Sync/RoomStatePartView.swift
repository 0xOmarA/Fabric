package import FabricCore
package import FabricJSON

/// One part of a room's partitioned state array (backbone 2.1 state parts; DC 6.4 step 5a).
///
/// The stream reader leaves a state array larger than its part budget (2,000 events or 2 MiB) out of the
/// room's view (`StateArray.partitioned`) and yields its elements in parts; each part becomes one
/// `RoomStatePartView`, decoded per item with the container rule of its room, so DC applies it as its own
/// transaction with bounded memory.
///
/// ```swift
/// for array in member.partitions {
///     var parts = try reader.parts(of: array)
///     while let part = try parts.next() {
///         let view = try RoomStatePartView(member: member, array: array, part: part)
///     }
/// }
/// ```
package struct RoomStatePartView: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The membership section the room appeared in.
    package let membership: MembershipGroup
    /// Which state array the part belongs to.
    package let array: StateArrayKind
    /// The part's position in its array, from 0.
    package let index: Int
    /// The part's events.
    package let events: StatePartEvents

    /// Decodes one part of `array` of `member`.
    package init(member: IndexedMember, array: IndexedArray, part: JSONStreamPart) throws(SyncPartError) {
        guard let membership = MembershipGroup(key: member.group) else {
            throw .unknownMembershipGroup(member.group)
        }
        guard let room = try? RoomId(member.key.rawValue) else {
            throw .invalidRoomId(member.key.rawValue)
        }
        guard let kind = StateArrayKind(path: array.path) else {
            throw .unknownArray(array.path)
        }
        self.room = room
        self.membership = membership
        self.array = kind
        index = part.index
        switch kind {
        case .state, .stateAfter:
            events = .roomState(part.elements.map { StateEvents.decode($0, room: room) })
        case .inviteState, .knockState:
            events = .stripped(part.elements.map { Decoded<StrippedStateEvent>.decode(from: $0) })
        }
    }
}

/// The state arrays of a room section that may be partitioned (`JSONStreamLayout.syncResponse`).
package enum StateArrayKind: Sendable, Hashable, CaseIterable {
    /// Legacy `state.events`.
    case state
    /// `state_after.events`.
    case stateAfter
    /// `invite_state.events`.
    case inviteState
    /// `knock_state.events`.
    case knockState

    /// The kind of the array at `path` relative to its room, or `nil` for another path.
    init?(path: [JSONKey]) {
        guard let kind = Self.allCases.first(where: { $0.path == path }) else {
            return nil
        }
        self = kind
    }

    /// The array's path relative to its room.
    var path: [JSONKey] {
        switch self {
        case .state: ["state", "events"]
        case .stateAfter: ["state_after", "events"]
        case .inviteState: ["invite_state", "events"]
        case .knockState: ["knock_state", "events"]
        }
    }
}

/// The events of one state part.
package enum StatePartEvents: Sendable, Equatable {
    /// Room state events (`state`, `state_after`), each a state event of the container room.
    case roomState([Decoded<TimelineEvent>])
    /// Stripped state events (`invite_state`, `knock_state`).
    case stripped([Decoded<StrippedStateEvent>])
}

/// Why a stream part could not be attributed to a room's state array.
package enum SyncPartError: Error, Sendable, Equatable {
    /// The member belongs to a membership group this spec version does not define.
    case unknownMembershipGroup(JSONKey)
    /// The member key is not a room ID.
    case invalidRoomId(String)
    /// The array path is not one of the state arrays.
    case unknownArray([JSONKey])
}
