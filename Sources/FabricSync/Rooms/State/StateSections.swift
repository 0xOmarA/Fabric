internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// A room delta's state sections read as state items, with the semantics of its `RoomStateUpdate` decided
/// (DC 6.6): which events write keys and in what order, which timeline events only feed the encryption state,
/// and whether the block is a complete snapshot.
struct StateSections {
    /// The state block's items, in server order.
    let block: [StateItem]
    /// Legacy rooms only: the timeline's state events, replayed after the block in timeline order.
    let replay: [StateItem]
    /// `state_after` rooms only: the timeline's `m.room.encryption` events, which never touch the state map.
    let timelineEncryption: [StateItem]
    /// The room's `m.room.create` the delta carries, readable: in the block, or for a legacy room in the replayed
    /// timeline.
    let create: StateItem?
    /// The scope the block is applied with: a block that carries the room's create event is complete (D24), and so
    /// is a legacy block whose replayed timeline carries it, since that timeline then starts at the room's creation
    /// and the block plus the replay is the whole state (a server without `state_after`, DC 6.10).
    let effectiveScope: SnapshotScope
    /// Block events that could not be applied.
    let skipped: [StateSkipReason]
    /// The timeline's state events, read for the `unsigned.prev_content` of an own member event the block carries
    /// without it (`OwnMembershipEvent.previous`), and for the own member event itself when the block lacks one.
    private let timeline: [StateItem]
    /// Whether the block is `state_after`, which the timeline's state events never touch.
    private let blockIsStateAfter: Bool
    /// The senders of the timeline's events when the block's members were lazy-loaded, whose member events alone a
    /// lazy-loaded block carries; `nil` otherwise.
    private let lazyMemberSenders: Set<UserId>?

    /// The sections of `delta` in `room`.
    init(_ delta: RoomDelta, room: RoomId) {
        let block: StateBlock
        let scope: SnapshotScope
        let timeline = Self.items(delta.timeline.events.map { StateItem.reading($0, room: room) })
        self.timeline = timeline
        switch delta.state {
        case .after(let after, let afterScope):
            block = after
            scope = afterScope
            replay = []
            timelineEncryption = timeline.filter { $0.type.rawValue == StateTypes.encryption && $0.stateKey.rawValue.isEmpty }
            blockIsStateAfter = true
        case .beforeThenTimeline(let before, let beforeScope):
            block = before
            scope = beforeScope
            replay = timeline
            timelineEncryption = []
            blockIsStateAfter = false
        }
        let readings = block.events.map { StateItem.reading($0, room: room) }
        self.block = Self.items(readings)
        skipped = Self.skips(readings)
        create = Self.create(in: self.block) ?? Self.create(in: replay)
        switch (scope, create) {
        case (.delta, .some): effectiveScope = .complete(types: StateTypeSelection(types: .all, members: .complete))
        case (.delta, .none), (.complete, _): effectiveScope = scope
        }
        if case .complete(let selection) = effectiveScope, case .lazy = selection.members {
            lazyMemberSenders = Set(delta.timeline.events.compactMap { decoded -> UserId? in
                guard case .valid(let event, _) = decoded else {
                    return nil
                }
                return event.sender
            })
        } else {
            lazyMemberSenders = nil
        }
    }

    /// The last readable `m.room.create` of `items`.
    private static func create(in items: [StateItem]) -> StateItem? {
        items.last { item in
            guard item.type.rawValue == StateTypes.create, item.stateKey.rawValue.isEmpty, case .decoded = item.content else {
                return false
            }
            return true
        }
    }

    /// Whether the block or the replay writes the room's power levels.
    var writesPowerLevels: Bool {
        (block + replay).contains { $0.type.rawValue == StateTypes.powerLevels && $0.stateKey.rawValue.isEmpty }
    }

    /// `state_after` rooms only: the timeline's last event of each key that decides who gets the room's keys while the
    /// block carries another event of that key or none, in timeline order. Those keys are the member events of users
    /// other than `account` (the recipients) and `m.room.history_visibility` (whether invited members get the keys, and
    /// the `shared_history` flag of new sessions). `m.room.encryption` already reaches the encryption state from the
    /// timeline (`timelineEncryption`), and the account's own membership is read back when a delta contradicts it
    /// (DC 9.1).
    ///
    /// A block whose members were lazy-loaded (the skeleton's and the bootstrap's filters set `lazy_load_members`)
    /// carries only the member events of the timeline's senders (spec `lazy_load_members`), so a member event of anyone
    /// else (an invite, a kick, a ban of a user who sent nothing) is missing by request, not lagging, and is not listed.
    /// Such a block leaves the member list partial anyway, and a member read planned before it never completes the list
    /// (`MemberCapture.admits`), so nothing is lost; a member event of a sender (a join is sent by the joiner) still is.
    /// A delta Fabric asked for whole that a server lazy-loaded anyway cannot be told from one that lags, so its missing
    /// member events are still listed: the room is refreshed, which costs a request and never shares a key.
    ///
    /// A `state_after` block is the state at the end of the timeline, so it holds each key's last timeline event. A
    /// server can take it from the room's state before the timeline's last event: tuwunel wakes a long poll and
    /// releases the event's stream position when it appends the event, and moves the room's current state to it only
    /// afterwards, so a sync answered in between carries a join in its timeline and a `state_after` without it. A final
    /// part's block lacks the other members' keys, which the room's earlier parts wrote, so the caller compares these
    /// events with the stored keys.
    func keyDecidingStateOutsideBlock(except account: UserId) -> [StateItem] {
        guard blockIsStateAfter else {
            return []
        }
        let senders = lazyMemberSenders
        let deciding = { (item: StateItem) -> Bool in
            guard item.isMember else {
                return item.type.rawValue == StateTypes.historyVisibility && item.stateKey.rawValue.isEmpty
            }
            guard !item.stateKey.rawValue.utf8.elementsEqual(account.rawValue.utf8) else {
                return false
            }
            return senders?.contains { $0.rawValue.utf8.elementsEqual(item.stateKey.rawValue.utf8) } ?? true
        }
        return timelineStateOutsideBlock(where: deciding)
    }

    /// `state_after` rooms only: the timeline's last event of each other state key (every type but members and
    /// `m.room.history_visibility`: power levels, name, topic, canonical alias, join rules, encryption, a successor's
    /// tombstone and any custom type) while the block carries another event of that key or none, in timeline order.
    ///
    /// The same lag as `keyDecidingStateOutsideBlock`'s: tuwunel 1.9.3 answers a long poll between appending a state
    /// event and moving the room's current state to it, for these types as for members, so the block holds the state
    /// before the change. No later batch repeats the event, so without a read of the room's state the old levels, name or
    /// alias would stay for good (found by the second test-strength audit, B23). None of these keys decides who gets the
    /// room's keys, so the room's sends do not wait for the read.
    func otherStateOutsideBlock() -> [StateItem] {
        guard blockIsStateAfter else {
            return []
        }
        return timelineStateOutsideBlock { item in
            !item.isMember && !(item.type.rawValue == StateTypes.historyVisibility && item.stateKey.rawValue.isEmpty)
        }
    }

    /// The timeline's last event of each key `selected` admits whose block carries another event of that key or none, in
    /// timeline order.
    private func timelineStateOutsideBlock(where selected: (StateItem) -> Bool) -> [StateItem] {
        var held: [StateKeyOfType: EventId] = [:]
        for item in block where selected(item) {
            held[StateKeyOfType(item)] = item.eventId
        }
        var seen = Set<StateKeyOfType>()
        var outside: [StateItem] = []
        for item in timeline.reversed() where selected(item) && seen.insert(StateKeyOfType(item)).inserted {
            if held[StateKeyOfType(item)] != item.eventId {
                outside.append(item)
            }
        }
        return outside.reversed()
    }

    /// The membership of the last own member event with a membership the spec defines: in the block, then in
    /// the replayed timeline.
    func ownMembership(of account: UserId) -> OwnMembership? {
        (block + replay).reversed().lazy.compactMap { item -> OwnMembership? in
            guard item.type.rawValue == StateTypes.member, item.stateKey.rawValue.utf8.elementsEqual(account.rawValue.utf8),
                case .decoded(let view) = item.content, let content = try? MemberContent(json: view)
            else {
                return nil
            }
            return OwnMembershipMachine.membership(of: content.membership)
        }.first
    }

    /// The last own member event with a membership the spec defines, as the held-room rule reads it (DC 10.5): its
    /// membership, sender, stated reason, and the membership before it that its `unsigned.prev_content` states, here
    /// or on the same event in the timeline.
    ///
    /// The state block and the replayed timeline come first; without an own member event there, the timeline's last
    /// one answers. A `state_after` block can lack the event the timeline carries: a server that lists the room as
    /// left before it updated the room's current state (tuwunel between appending a ban and setting the room state)
    /// sends `state_after` from the state before the event. The membership is then read back from the server
    /// (`needsOwnMembershipRead`), and the timeline's event still names who removed or banned the user and why.
    func ownMembershipEvent(of account: UserId) -> OwnMembershipEvent? {
        for item in (block + replay).reversed() + timeline.reversed() {
            guard item.type.rawValue == StateTypes.member, item.stateKey.rawValue.utf8.elementsEqual(account.rawValue.utf8),
                case .decoded(let view) = item.content, let content = try? MemberContent(json: view),
                let membership = OwnMembershipMachine.membership(of: content.membership)
            else {
                continue
            }
            let previous =
                Self.previousMembership(in: item)
                ?? timeline.last { $0.eventId == item.eventId }.flatMap(Self.previousMembership(in:))
            return OwnMembershipEvent(
                membership: membership, sender: item.sender, reason: content.reason, previous: previous.map(PreviousMembership.stated) ?? .notStated)
        }
        return nil
    }

    /// The membership `unsigned.prev_content` of `item` states, when it states one the spec defines.
    private static func previousMembership(in item: StateItem) -> OwnMembership? {
        guard let root = try? item.raw.document().root, let text = try? root.member("unsigned").member("prev_content").member("membership").string()
        else {
            return nil
        }
        return OwnMembershipMachine.membership(of: MembershipState(wireValue: text))
    }

    /// The items of `readings`, in order.
    static func items(_ readings: [StateItemReading]) -> [StateItem] {
        readings.compactMap { reading in
            guard case .item(let item) = reading else {
                return nil
            }
            return item
        }
    }

    /// The skip reasons of `readings`, in order.
    static func skips(_ readings: [StateItemReading]) -> [StateSkipReason] {
        readings.compactMap { reading in
            guard case .skipped(let reason) = reading else {
                return nil
            }
            return reason
        }
    }
}

/// A state key with its type: what one `room_state` row holds.
private struct StateKeyOfType: Hashable {
    /// The event type.
    let type: EventType
    /// The state key.
    let stateKey: StateKey

    /// The key `item` writes.
    init(_ item: StateItem) {
        type = item.type
        stateKey = item.stateKey
    }
}

/// The user's own member event as the held-room rule reads it (DC 10.5).
struct OwnMembershipEvent: Sendable, Equatable {
    /// The membership it states.
    let membership: OwnMembership
    /// Who sent it: the user (a leave from any of the user's devices) or another user (a removal, a ban, an unban).
    let sender: UserId
    /// The `reason` it states.
    let reason: String?
    /// The membership before it, when the event says.
    let previous: PreviousMembership
}

/// The membership before an own member event, as its `unsigned.prev_content` gives it.
enum PreviousMembership: Sendable, Equatable {
    /// The event states this previous membership.
    case stated(OwnMembership)
    /// The event carries no `prev_content` with a membership the spec defines.
    case notStated
}
