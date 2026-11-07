import FabricCore
import FabricJSON

/// `/sync` from the model's stream: every event, to-device message, account-data write and device-list change takes the
/// next stream position, and `next_batch` is `m<position>`.
///
/// For a device and `since` the answer holds what has a later position and concerns the device:
/// - `rooms.join`: a room joined at `since` gives its later events, with `limited: false` and no state while they are
///   at most `timelineLimit`; with more it gives the last `timelineLimit`, `limited`, with the state the skipped gap
///   changed (each changed piece as it stands before the window), as tuwunel does; a room joined since gives its
///   events after `since` (at most the last `timelineLimit`), always `limited`, as tuwunel does; every joined room of
///   an initial sync gives the last `timelineLimit` events, `limited` when older ones exist; the last two with the
///   state before their events;
/// - `rooms.invite`: a room the user was invited to since, with the stripped state tuwunel stores with the invite (those
///   of `create`, `join_rules`, `canonical_alias`, `name`, `avatar`, the inviter's membership, `encryption` and `topic`
///   the room had just before the invite) and the invite;
/// - `rooms.leave`: a room the user left since (`ModelState.leftPosition(of:in:)`: a leave or ban event, or a leave
///   that wrote none), once, with the room's events after `since` up to the leave as a room joined at `since` gives
///   its new events (at most the last `timelineLimit`; with more `limited`, with the state the skipped gap changed),
///   as tuwunel does; a leave that wrote no event, with no event of the room in between, with an empty timeline and
///   in `state` the room's state at the leave, or only what the room's events after the leave changed when it wrote
///   some, as tuwunel does; a room the server does not hold with no events and the stand-in leave in `state`, as
///   tuwunel gives it; an initial sync lists none. One difference from tuwunel is deliberate: a window that begins at
///   the room's `m.room.create` (a room created after `since` that wrote at most `timelineLimit` events up to the
///   leave) has no `state` here, the spec's answer, as `state` runs up to the start of the timeline; tuwunel finds no
///   state before `m.room.create` and adds the room's whole state at the leave, which only repeats the timeline;
/// - `account_data` and each joined room's `account_data`: the latest write of each type;
/// - each joined room's `ephemeral`: its `m.receipt` event with the receipts written after `since`
///   (`ModelState.ephemeral(of:after:for:)`), every current one in an initial `/sync`, and its `m.typing` event when
///   the room's typing changed after `since` (`TypingRoutes.swift`), typing that expired by `now` dropped first;
/// - `rooms.knock`: a room the user knocked on since, with the stripped state tuwunel gives a knock (the invite's list
///   with the knock itself, `KnockRoutes.swift`), once;
/// - `to_device`: the device's queued messages (`content`, `sender`, `type`); a `/sync` from a position acknowledges and
///   drops the messages up to it, so repeating a `since` delivers its messages again, as tuwunel does;
/// - `device_lists.changed`: the user and the users who share a joined room with the user, whose keys changed after
///   `since`, or at any position for an initial sync, as tuwunel lists the uploader and room mates there too;
/// - each joined room's `summary`: the joined and invited member counts in an initial `/sync` and whenever either count
///   changed since `since`, as tuwunel gives them (`m.heroes`, and tuwunel's choice in other sections, which depends on
///   its earlier answers, are not modelled);
/// - `device_one_time_keys_count` and `device_unused_fallback_key_types`, always.
///
/// An inline `filter` with a `room.rooms` list limits the room sections to those rooms, as tuwunel does (a bootstrap
/// chunk's `/sync`, DC 6.5); the rest of a filter is not modelled.
///
/// An incremental answer with no rooms, account data, to-device messages or device-list changes is not given: the
/// request is left to the server's long-poll rule, and any later write that concerns the device answers it.
extension ModelState {
    /// The `/sync` answer for `device` from `since` (absent for an initial sync) at the server's wall clock `now`, or
    /// `nil` when an incremental answer would be empty.
    mutating func sync(for device: DeviceRef, since: Int?, rooms filter: Set<String>? = nil, now: ServerInstant) -> ServerResponse? {
        guard let index = deviceIndex(device) else {
            return nil
        }
        expireTyping(now: now)
        if let since {
            devices[index].toDevice.removeAll { $0.position <= since }
        }
        let user = device.user
        let from = since ?? 0
        let rooms = roomSections(for: user, since: since, only: filter)
        let accountData = latestAccountData(of: user, room: nil, after: from)
        let toDevice = devices[index].toDevice.filter { $0.position > from }
        let changed = Set(deviceListChanges.filter { $0.position > from && sharesRoom(user, with: $0.user) }.map(\.user))
            .sorted()
        let empty = rooms.isEmpty && accountData.isEmpty && toDevice.isEmpty && changed.isEmpty
        if since != nil, empty {
            return nil
        }
        var members = [ModelMember("next_batch", .string("m\(position)"))]
        if !accountData.isEmpty {
            members.append(ModelMember("account_data", .members([ModelMember("events", .array(accountData))])))
        }
        if !rooms.isEmpty {
            members.append(ModelMember("rooms", .members(rooms)))
        }
        if !toDevice.isEmpty {
            let events = toDevice.map { message -> JSONValue in
                .members([
                    ModelMember("content", message.content), ModelMember("sender", .string(message.sender)),
                    ModelMember("type", .string(message.type)),
                ])
            }
            members.append(ModelMember("to_device", .members([ModelMember("events", .array(events))])))
        }
        if !changed.isEmpty {
            members.append(
                ModelMember("device_lists", .members([ModelMember("changed", .array(changed.map { .string($0) }))])))
        }
        members.append(ModelMember("device_one_time_keys_count", devices[index].oneTimeKeyCounts))
        members.append(ModelMember("device_unused_fallback_key_types", devices[index].unusedFallbackTypes))
        return .ok(.members(members))
    }

    /// The `join`, `invite`, `knock` and `leave` sections that have something for `user` after `since`.
    private func roomSections(for user: String, since: Int?, only filter: Set<String>?) -> [ModelMember] {
        var joined: [ModelMember] = []
        var invited: [ModelMember] = []
        var knocked: [ModelMember] = []
        var left: [ModelMember] = []
        for id in roomOrder where filter.map({ $0.contains(id) }) ?? true {
            guard let room = rooms[id] else {
                continue
            }
            let before = since.flatMap { room.membership(of: user, atPosition: $0) }
            switch room.membership(of: user) {
            case "join":
                let window: TimelineWindow =
                    since.map { before == "join" ? .joinedAt($0) : .joinedSince($0) } ?? .initial
                if let section = joinedSection(room, user: user, window: window) {
                    joined.append(ModelMember(id, section))
                }
            case "invite" where before != "invite":
                invited.append(ModelMember(id, invitedSection(room, user: user)))
            case "invite":
                continue
            case "knock" where before != "knock":
                knocked.append(ModelMember(id, knockedSection(room, user: user)))
            case "knock":
                continue
            default:
                if let since, let leftAt = leftPosition(of: user, in: id), leftAt > since {
                    left.append(ModelMember(id, leftSection(room, user: user, since: since, through: leftAt)))
                }
            }
        }
        if let since {
            var latest: [String: LocalLeave] = [:]
            for leave in localLeaves where leave.user == user && rooms[leave.room] == nil {
                latest[leave.room] = leave
            }
            for leave in latest.values.sorted(by: { $0.marker.position < $1.marker.position })
            where leave.marker.position > since {
                left.append(ModelMember(leave.room, unheldLeftSection(leave)))
            }
        }
        var sections: [ModelMember] = []
        if !invited.isEmpty {
            sections.append(ModelMember("invite", .members(invited)))
        }
        if !joined.isEmpty {
            sections.append(ModelMember("join", .members(joined)))
        }
        if !knocked.isEmpty {
            sections.append(ModelMember("knock", .members(knocked)))
        }
        if !left.isEmpty {
            sections.append(ModelMember("leave", .members(left)))
        }
        return sections
    }

    /// A joined room's section in `window`: at most the last `timelineLimit` events of the window; for a user joined
    /// at `since` all of them without state when they fit, else the state the skipped gap changed; otherwise the state
    /// before them; `nil` when an incremental one has nothing.
    private func joinedSection(_ room: RoomRecord, user: String, window: TimelineWindow) -> JSONValue? {
        var members: [ModelMember]
        let accountData: [JSONValue]
        switch window {
        case .joinedAt(let since):
            accountData = latestAccountData(of: user, room: room.id, after: since)
            if let events = eventsSince(since, upTo: room.events.count, of: room, for: user) {
                members = events
            } else if !accountData.isEmpty || ephemeral(of: room.id, after: since, for: user) != nil {
                members = [
                    ModelMember(
                        "timeline",
                        .members([
                            ModelMember("events", .array([])), ModelMember("limited", false),
                            ModelMember("prev_batch", .string("m\(since)")),
                        ]))
                ]
            } else {
                return nil
            }
        case .joinedSince(let since):
            accountData = latestAccountData(of: user, room: room.id, after: since)
            let first = room.events.firstIndex { $0.position > since } ?? room.events.count
            let start = max(room.events.count &- timelineLimit, first)
            members = lastEvents(
                of: room, for: user, in: start..<room.events.count, state: room.state(after: start), limited: true)
        case .initial:
            accountData = latestAccountData(of: user, room: room.id, after: 0)
            let start = max(room.events.count &- timelineLimit, 0)
            members = lastEvents(
                of: room, for: user, in: start..<room.events.count, state: room.state(after: start), limited: start > 0)
        }
        if let summary = summary(of: room, window: window) {
            members.append(ModelMember("summary", summary))
        }
        if let ephemeral = ephemeral(of: room.id, after: window.since, for: user) {
            members.append(ephemeral)
        }
        if !accountData.isEmpty {
            members.append(ModelMember("account_data", .members([ModelMember("events", .array(accountData))])))
        }
        return .members(members)
    }

    /// The `summary` of a joined room's section: `m.joined_member_count` and `m.invited_member_count` in an initial
    /// `/sync` and whenever either count differs from the one at `since` (a user who joined since meets changed counts),
    /// as tuwunel sends them; `nil` otherwise. Whether tuwunel sends counts in other sections depends on what its earlier
    /// answers to the device held, and it adds `m.heroes`; neither is modelled, and a client reads a missing summary as
    /// no news.
    private func summary(of room: RoomRecord, window: TimelineWindow) -> JSONValue? {
        let now = room.memberCounts(in: room.state)
        switch window {
        case .initial, .joinedSince:
            break
        case .joinedAt(let since):
            guard room.memberCounts(in: room.state(after: room.events.prefix { $0.position <= since }.count)) != now else {
                return nil
            }
        }
        return .members([
            ModelMember("m.joined_member_count", .number(JSONNumber(Int64(now.joined)))),
            ModelMember("m.invited_member_count", .number(JSONNumber(Int64(now.invited)))),
        ])
    }

    /// The `timeline`, and `state` when it is capped, of a section that gives `room`'s events after `since` that come
    /// before index `end`: all of them, not `limited` and without state, while they are at most `timelineLimit`; else
    /// the last `timelineLimit`, `limited`, with the state the skipped gap changed, each changed piece as it stands
    /// before them. tuwunel gives a room the user was joined to at `since` its new events so, and a room the user left
    /// since its events up to the leave (`load_left_room`), so a client meets a capped leave window as it does a capped
    /// join window. `nil` when no event lies in between.
    private func eventsSince(_ since: Int, upTo end: Int, of room: RoomRecord, for user: String) -> [ModelMember]? {
        let first = min(room.events.firstIndex { $0.position > since } ?? end, end)
        guard first < end else {
            return nil
        }
        let start = max(end &- timelineLimit, first)
        guard start > first else {
            return [
                ModelMember(
                    "timeline",
                    .members([
                        ModelMember("events", .array(room.events[first..<end].map { $0.clientEvent(for: user) })),
                        ModelMember("limited", false), ModelMember("prev_batch", .string("m\(since)")),
                    ]))
            ]
        }
        let atSince = room.state(after: first)
        let gapState = room.state(after: start).filter { atSince[$0.key] != $0.value }
        return lastEvents(of: room, for: user, in: start..<end, state: gapState, limited: true)
    }

    /// The `state` and `timeline` of a section whose timeline holds `room`'s events at the indices `window`: `state` as
    /// given (the full state before them, or only what a skipped gap changed), and `limited` as given.
    private func lastEvents(
        of room: RoomRecord, for user: String, in window: Range<Int>, state pieces: [StateKey: Int], limited: Bool
    ) -> [ModelMember] {
        let state = room.events(of: pieces)
        let start = window.lowerBound
        return [
            ModelMember("state", .members([ModelMember("events", .array(state.map { $0.clientEvent(for: user) }))])),
            ModelMember(
                "timeline",
                .members([
                    ModelMember("events", .array(room.events[window].map { $0.clientEvent(for: user) })),
                    ModelMember("limited", .bool(limited)),
                    ModelMember("prev_batch", .string("m\(start > 0 ? room.events[start &- 1].position : 0)")),
                ])),
        ]
    }

    /// An invited room's section: the stripped state an invitee sees, tuwunel's list in tuwunel's order, so a client
    /// learns from it whether the room is encrypted and what it is called and about, as it does from tuwunel.
    private func invitedSection(_ room: RoomRecord, user: String) -> JSONValue {
        .members([ModelMember("invite_state", .members([ModelMember("events", .array(strippedState(of: room, membershipOf: user)))]))])
    }

    /// A knocked room's section: the stripped state tuwunel keeps for a knock, the invite's list (`summary_stripped`),
    /// whose sender is the knocker: the knocker had no membership before the knock (or an earlier one, which is listed),
    /// so the knock comes once, last.
    private func knockedSection(_ room: RoomRecord, user: String) -> JSONValue {
        .members([ModelMember("knock_state", .members([ModelMember("events", .array(strippedState(of: room, membershipOf: user)))]))])
    }

    /// The stripped state tuwunel stores with `user`'s current membership event when it writes it (`summary_stripped`),
    /// read from the room's state just before that event: those of `create`, `join_rules`, `canonical_alias`, `name` and
    /// `avatar` the room had, the membership the event's sender had, those of `encryption` and `topic`, then the event
    /// itself. A change to the room after the event does not show, as tuwunel keeps what it stored.
    private func strippedState(of room: RoomRecord, membershipOf user: String) -> [JSONValue] {
        guard let index = room.state[StateKey(type: "m.room.member", key: user)] else {
            return []
        }
        let membership = room.events[index]
        let before = room.state(after: index)
        var keys = ["m.room.create", "m.room.join_rules", "m.room.canonical_alias", "m.room.name", "m.room.avatar"].map {
            StateKey(type: $0, key: "")
        }
        keys.append(StateKey(type: "m.room.member", key: membership.sender))
        keys.append(contentsOf: ["m.room.encryption", "m.room.topic"].map { StateKey(type: $0, key: "") })
        return keys.compactMap { before[$0] }.map { room.events[$0].stripped } + [membership.stripped]
    }

    /// A left room's section: the events after `since` up to and including position `leftAt`, the user's leave, at
    /// most the last `timelineLimit` of them (`eventsSince`). When the room wrote none in between (a leave that wrote
    /// no event), an empty timeline and in `state` the room's state at the leave, or, when the room wrote events after
    /// the leave, only the pieces they changed: tuwunel's `load_left_room` finds no state at `since` without an event
    /// after it and gives the whole state at the leave, else what changed from `since` to the room's current state.
    private func leftSection(_ room: RoomRecord, user: String, since: Int, through leftAt: Int) -> JSONValue {
        let end = room.events.prefix { $0.position <= leftAt }.count
        if let members = eventsSince(since, upTo: end, of: room, for: user) {
            return .members(members)
        }
        let atLeave = room.state(after: end)
        let pieces = end < room.events.count ? room.state.filter { atLeave[$0.key] != $0.value } : atLeave
        let state = room.events(of: pieces).map { $0.clientEvent(for: user) }
        return .members([
            ModelMember("state", .members([ModelMember("events", .array(state))])),
            ModelMember("timeline", .members([ModelMember("events", .array([])), ModelMember("limited", false)])),
        ])
    }

    /// The section of a room the server does not hold that `leave` marked left: tuwunel has no event of the room to
    /// give, so it gives an empty timeline and a stand-in leave of the user in `state`.
    private func unheldLeftSection(_ leave: LocalLeave) -> JSONValue {
        .members([
            ModelMember("state", .members([ModelMember("events", .array([leave.marker.clientEvent(for: leave.user)]))])),
            ModelMember(
                "timeline",
                .members([
                    ModelMember("events", .array([])), ModelMember("limited", false),
                    ModelMember("prev_batch", .string("m\(leave.marker.position)")),
                ])),
        ])
    }

    /// The latest account data of each type `user` wrote after `position`, global or of `room`, oldest type first.
    func latestAccountData(of user: String, room: String?, after position: Int) -> [JSONValue] {
        var latest: [String: AccountDataEntry] = [:]
        var order: [String] = []
        for entry in accountData where entry.user == user && entry.room == room && entry.position > position {
            if latest[entry.type] == nil {
                order.append(entry.type)
            }
            latest[entry.type] = entry
        }
        return order.compactMap { latest[$0] }.map { entry in
            .members([ModelMember("content", entry.content), ModelMember("type", .string(entry.type))])
        }
    }

    /// The rooms an inline `filter` of `request` limits its room sections to (`room.rooms`), as tuwunel honours it;
    /// `nil` when it names no room list (no filter, a filter ID, or one without `room.rooms`).
    static func roomFilter(of request: ServerRequest) -> Set<String>? {
        guard let text = request.queryValue("filter"), text.hasPrefix("{"), case .parsed(let document) = ServerRequestBody.bytes(Array(text.utf8)).json,
            let rooms = (try? document.root.value())?.field("room")?.field("rooms")?.arrayElements
        else {
            return nil
        }
        return Set(rooms.compactMap(\.textValue))
    }

    /// The stream position a `since` token names: `m<position>`, or `nil` for a token the model did not issue.
    static func position(of token: String) -> Int? {
        guard token.hasPrefix("m"), let value = Int(token.dropFirst()), value >= 0 else {
            return nil
        }
        return value
    }
}

/// Which events a joined room's `/sync` section covers.
private enum TimelineWindow {
    /// An initial `/sync`: the room's last events.
    case initial
    /// An incremental `/sync` from a position at which the user was already joined: the events after it, at most the
    /// last `timelineLimit`.
    case joinedAt(Int)
    /// An incremental `/sync` from a position before the user joined: the events after it, ending in the join.
    case joinedSince(Int)

    /// The `since` of an incremental `/sync`; `nil` for an initial one.
    var since: Int? {
        switch self {
        case .initial: nil
        case .joinedAt(let since), .joinedSince(let since): since
        }
    }
}
