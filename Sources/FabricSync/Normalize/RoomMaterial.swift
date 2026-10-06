internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// One room of a response, normalised up to the point where it is either applied whole or split into state parts
/// (DC 6.4 normalisation rules, backbone 2.1).
///
/// - Section precedence: the winning section supplies state, receipts, hints and the membership; a `leave` section
///   that lost still has its timeline ingested, before the winner's.
/// - State semantics per room: `state_after` when present, else legacy `state` followed by the timeline's state
///   events (D3); a room without either uses the legacy semantics with an empty block, so a server that ignored
///   `use_state_after` still has its timeline state events applied.
/// - De-duplication: an event repeated within the timeline keeps its first position.
/// - Receipts are coalesced and typing is kept apart (`RoomEphemeral`).
struct RoomMaterial {
    /// The room.
    let room: RoomId
    /// The winning section's group.
    let group: MembershipGroup
    /// The membership section with its stripped state.
    let section: MembershipSection
    /// How the room's state block is applied.
    let semantics: StateSemantics
    /// The state block's events, inline or partitioned.
    let state: StateArray
    /// The timeline, de-duplicated, the preceding leave timeline first.
    let timeline: TimelineBatch
    /// Receipts and typing.
    let ephemeral: RoomEphemeral
    /// Room account data.
    let accountData: [Decoded<AccountDataEvent>]
    /// Server hints.
    let hints: ServerRoomHints
    /// The room's bytes.
    let raw: RawJSON
    /// The scope of the room's state block in this response.
    let scope: SnapshotScope
    /// The indexed member of the winning section.
    let member: IndexedMember

    /// The material of `sections` in `frame`; stripped state partitioned by the reader is read back whole, since an
    /// invite carries few events and `room_invite` keeps them as one array.
    static func of(_ sections: RoomSections, frame: ResponseFrame, reader: JSONStreamReader) throws(JSONStreamError) -> RoomMaterial {
        let leaveTimeline = sections.precedingLeave?.timeline
        switch sections.winner.body {
        case .joined(let joined):
            let state = Self.stateFields(joined.state)
            return RoomMaterial(
                room: sections.room, group: .join, section: .join, semantics: state.semantics, state: state.array,
                timeline: Self.batch(joined.timeline, after: leaveTimeline, limit: frame.timelineLimit),
                ephemeral: RoomEphemeral(joined.ephemeral), accountData: (sections.precedingLeave?.accountData ?? []) + joined.accountData,
                hints: joined.hints, raw: sections.raw, scope: frame.blockScope, member: sections.winnerMember)
        case .left(let left):
            let state = Self.stateFields(left.state)
            return RoomMaterial(
                room: sections.room, group: .leave, section: .leave, semantics: state.semantics, state: state.array,
                timeline: Self.batch(left.timeline, after: nil, limit: frame.timelineLimit), ephemeral: .none,
                accountData: left.accountData, hints: .none, raw: sections.raw, scope: frame.blockScope, member: sections.winnerMember)
        case .invited(let stripped):
            let events = try Self.strippedEvents(stripped, member: sections.winnerMember, reader: reader)
            return Self.stripped(.invite(StrippedRoomState(events: events)), group: .invite, sections: sections, leave: leaveTimeline, frame: frame)
        case .knocked(let stripped):
            let events = try Self.strippedEvents(stripped, member: sections.winnerMember, reader: reader)
            return Self.stripped(.knock(StrippedRoomState(events: events)), group: .knock, sections: sections, leave: leaveTimeline, frame: frame)
        }
    }

    /// The events the room applies: its state block (inline or partitioned), its timeline and its receipts.
    var eventCount: Int {
        stateCount + timeline.events.count + ephemeral.receipts.count
    }

    /// The state block's event count.
    var stateCount: Int {
        switch state {
        case .inline(let events): events.count
        case .partitioned(let array): array.count
        }
    }

    /// The room's bytes, partitioned arrays included.
    var byteCount: Int {
        switch state {
        case .inline: raw.bytes.count
        case .partitioned(let array): raw.bytes.count + array.array.range.count
        }
    }

    /// Whether the room fits one transaction of `budget` on its own.
    func fits(_ budget: SegmentBudget) -> Bool {
        guard case .inline = state else {
            return false
        }
        return eventCount <= budget.events && byteCount <= budget.bytes
    }

    /// The room's whole delta; only for a room whose state is inline.
    func wholeDelta(state events: [Decoded<TimelineEvent>]) -> RoomDelta {
        RoomDelta(
            room: room, section: section, state: semantics.update(StateBlock(events: events), scope: scope), timeline: timeline,
            receipts: ephemeral.receipts, accountData: accountData, hints: hints)
    }

    /// The material of an invite or knock: no state block; a preceding leave's timeline is still ingested.
    private static func stripped(
        _ section: MembershipSection, group: MembershipGroup, sections: RoomSections, leave: FabricProtocol.TimelineView?, frame: ResponseFrame
    ) -> RoomMaterial {
        let timeline =
            leave.map { Self.batch($0, after: nil, limit: frame.timelineLimit) }
            ?? TimelineBatch(events: [], limited: .absent, prevBatch: nil, requestedLimit: frame.timelineLimit)
        return RoomMaterial(
            room: sections.room, group: group, section: section, semantics: .after, state: .inline([]), timeline: timeline,
            ephemeral: .none, accountData: sections.precedingLeave?.accountData ?? [], hints: .none, raw: sections.raw, scope: .delta,
            member: sections.winnerMember)
    }

    /// The state field a room's block comes from and its semantics.
    private static func stateFields(_ fields: RoomStateFields) -> StateChoice {
        if let after = fields.stateAfter {
            return StateChoice(semantics: .after, array: after)
        }
        return StateChoice(semantics: .beforeThenTimeline, array: fields.legacyState ?? .inline([]))
    }

    /// The timeline with an optional earlier timeline in front, de-duplicated by event ID. A combined batch keeps the
    /// earlier batch's `prev_batch` and is limited when either part was.
    private static func batch(_ view: FabricProtocol.TimelineView, after earlier: FabricProtocol.TimelineView?, limit: TimelineLimit) -> TimelineBatch {
        var seen: Set<EventId> = []
        let events = ((earlier?.events ?? []) + view.events).filter { decoded in
            guard case .valid(let event, _) = decoded else {
                return true
            }
            return seen.insert(event.eventId).inserted
        }
        let limited = earlier.map { Self.combined($0.limited, view.limited) } ?? view.limited
        let prevBatch = (earlier ?? view).prevBatch.value
        return TimelineBatch(events: events, limited: limited, prevBatch: prevBatch, requestedLimit: limit)
    }

    /// The flag of two timelines read as one: limited when either was, not limited only when both said so.
    private static func combined(_ first: LimitedFlag, _ second: LimitedFlag) -> LimitedFlag {
        switch (first, second) {
        case (.limited, _), (_, .limited): .limited
        case (.notLimited, .notLimited): .notLimited
        case (.notLimited, .absent), (.absent, .notLimited), (.absent, .absent): .absent
        }
    }

    /// The stripped events of an invite or knock section.
    private static func strippedEvents(_ array: StrippedStateArray, member: IndexedMember, reader: JSONStreamReader) throws(JSONStreamError)
        -> [Decoded<StrippedStateEvent>]
    {
        switch array {
        case .inline(let events):
            return events
        case .partitioned(let partitioned):
            var parts = try reader.parts(of: partitioned.array)
            var events: [Decoded<StrippedStateEvent>] = []
            while let part = try parts.next() {
                events += part.elements.map { Decoded<StrippedStateEvent>.decode(from: $0) }
            }
            return events
        }
    }
}

/// How a room's state block is applied (DC 6.6).
enum StateSemantics {
    /// `state_after`: replaces the listed keys; timeline state events do not touch state.
    case after
    /// Legacy `state`, then the timeline's state events in order.
    case beforeThenTimeline

    /// The state update of `block` under these semantics.
    func update(_ block: StateBlock, scope: SnapshotScope) -> RoomStateUpdate {
        switch self {
        case .after: .after(block, scope: scope)
        case .beforeThenTimeline: .beforeThenTimeline(block, scope: scope)
        }
    }
}

/// A room's chosen state field.
private struct StateChoice {
    /// Its semantics.
    let semantics: StateSemantics
    /// Its events.
    let array: StateArray
}
