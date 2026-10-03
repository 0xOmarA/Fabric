package import FabricCore
package import FabricJSON

/// One room of one membership section of a `/sync` response, decoded item by item (backbone 2.1 "Parse to
/// normalise"; spec `sync.yaml` `JoinedRoom`, `InvitedRoom`, `KnockedRoom`, `LeftRoom`).
///
/// Built from one `JSONStreamItem.member`. A state array the stream reader partitioned reads as
/// `.partitioned` here and its events arrive as `RoomStatePartView`s, so the normaliser never holds more
/// than one part of a large room (backbone 2.1 state parts). Events are `Decoded` per item; a defect in the
/// room's structure (a `timeline` that is not an object) makes the whole room malformed instead
/// (`SyncSectionView.malformed`), which DC turns into a quarantine gap (DC 6.9).
package struct RoomSectionView: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The membership section the room appeared in, with its content.
    package let body: RoomSectionBody

    /// The section the room appeared in.
    package var membership: MembershipGroup {
        switch body {
        case .joined: .join
        case .invited: .invite
        case .knocked: .knock
        case .left: .leave
        }
    }

    /// Decodes the room `member` of the group `group`.
    init(room: RoomId, group: MembershipGroup, member: IndexedMember, view: JSONView) throws(JSONDecodingError) {
        self.room = room
        guard view.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: view.kind))
        }
        let partitioned = PartitionedArrays(member.partitions)
        switch group {
        case .join:
            body = .joined(try JoinedRoomView(json: view, room: room, partitioned: partitioned))
        case .invite:
            body = .invited(try StrippedStateArray.read("invite_state", of: view, partitioned: partitioned))
        case .knock:
            body = .knocked(try StrippedStateArray.read("knock_state", of: view, partitioned: partitioned))
        case .leave:
            body = .left(try LeftRoomView(json: view, room: room, partitioned: partitioned))
        }
    }
}

/// A membership section of `rooms`.
package enum MembershipGroup: Sendable, Hashable, CaseIterable {
    /// `rooms.join`.
    case join
    /// `rooms.invite`.
    case invite
    /// `rooms.knock`.
    case knock
    /// `rooms.leave`.
    case leave

    /// The section named `key`, or `nil` for a section this spec version does not define.
    init?(key: JSONKey) {
        guard let group = Self.allCases.first(where: { $0.key == key }) else {
            return nil
        }
        self = group
    }

    /// The section's key under `rooms`.
    var key: JSONKey {
        switch self {
        case .join: "join"
        case .invite: "invite"
        case .knock: "knock"
        case .leave: "leave"
        }
    }
}

/// The content of a room section, by membership.
package enum RoomSectionBody: Sendable, Equatable {
    /// `rooms.join`.
    case joined(JoinedRoomView)
    /// `rooms.invite`: the invite's stripped state.
    case invited(StrippedStateArray)
    /// `rooms.knock`: the knock's stripped state.
    case knocked(StrippedStateArray)
    /// `rooms.leave`.
    case left(LeftRoomView)
}

/// A joined room (spec `JoinedRoom`).
package struct JoinedRoomView: Sendable, Equatable {
    /// `summary`.
    package let summary: RoomSummaryHints
    /// `state` and `state_after`.
    package let state: RoomStateFields
    /// `timeline`.
    package let timeline: TimelineView
    /// `ephemeral.events`.
    package let ephemeral: [Decoded<EphemeralEvent>]
    /// `account_data.events`.
    package let accountData: [Decoded<AccountDataEvent>]
    /// `unread_notifications`.
    package let unread: UnreadNotificationCounts
    /// `unread_thread_notifications`.
    package let threadUnread: HintField<[ThreadNotificationCounts]>

    /// Decodes a joined room of `room`.
    init(json: JSONView, room: RoomId, partitioned: PartitionedArrays) throws(JSONDecodingError) {
        summary = try json.decodeIfPresent(RoomSummaryHints.self, at: "summary") ?? .none
        state = try RoomStateFields(json: json, room: room, partitioned: partitioned)
        timeline = try TimelineView.read(of: json, room: room)
        ephemeral = try EventList.read("ephemeral", of: json)
        accountData = try EventList.read("account_data", of: json)
        unread = try json.decodeIfPresent(UnreadNotificationCounts.self, at: "unread_notifications") ?? .none
        threadUnread = HintField.read("unread_thread_notifications", of: json, ThreadNotificationCounts.entries)
    }

    /// The server hints of this room.
    package var hints: ServerRoomHints {
        ServerRoomHints(summary: summary, unread: unread, threadUnread: threadUnread)
    }
}

/// A left room (spec `LeftRoom`): its final state, timeline and account data.
package struct LeftRoomView: Sendable, Equatable {
    /// `state` and `state_after`.
    package let state: RoomStateFields
    /// `timeline`.
    package let timeline: TimelineView
    /// `account_data.events`.
    package let accountData: [Decoded<AccountDataEvent>]

    /// Decodes a left room of `room`.
    init(json: JSONView, room: RoomId, partitioned: PartitionedArrays) throws(JSONDecodingError) {
        state = try RoomStateFields(json: json, room: room, partitioned: partitioned)
        timeline = try TimelineView.read(of: json, room: room)
        accountData = try EventList.read("account_data", of: json)
    }
}

/// A room's two state fields; with `use_state_after` a server sends `state_after`, but may fall back to
/// legacy `state` per room (DC D3), so ingestion decides per room (DC 6.6).
package struct RoomStateFields: Sendable, Equatable {
    /// `state_after.events`, when present.
    package let stateAfter: StateArray?
    /// Legacy `state.events`, when present.
    package let legacyState: StateArray?

    /// Decodes both fields.
    init(json: JSONView, room: RoomId, partitioned: PartitionedArrays) throws(JSONDecodingError) {
        stateAfter = try StateArray.read("state_after", of: json, room: room, partitioned: partitioned)
        legacyState = try StateArray.read("state", of: json, room: room, partitioned: partitioned)
    }
}
