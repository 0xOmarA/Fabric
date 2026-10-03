package import FabricCore
package import FabricJSON

/// One room's part of a normalised sync batch: built once by DC's normaliser, consumed by the writer
/// (DC 6.4; backbone 2.1 `NormalizedSegment`).
///
/// The shape is protocol-independent (DC 6.1): the normaliser has already resolved section precedence,
/// de-duplicated events, decided per room whether state is `state_after` or legacy, and coalesced receipts.
/// A room applied in state parts carries only its final part's state here (`RoomStatePart` holds the rest).
package struct RoomDelta: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The membership section that won for this room, with stripped state for invites and knocks.
    package let section: MembershipSection
    /// The state update, with its semantics decided per room (DC D3).
    package let state: RoomStateUpdate
    /// The timeline batch in server order, de-duplicated by event ID.
    package let timeline: TimelineBatch
    /// Receipts, coalesced to the latest per (user, type, thread).
    package let receipts: [Decoded<ReceiptEntry>]
    /// Room account data by type.
    package let accountData: [Decoded<AccountDataEvent>]
    /// Server hints kept as hints (Law 17).
    package let hints: ServerRoomHints

    /// A delta from its parts.
    package init(
        room: RoomId, section: MembershipSection, state: RoomStateUpdate, timeline: TimelineBatch, receipts: [Decoded<ReceiptEntry>],
        accountData: [Decoded<AccountDataEvent>], hints: ServerRoomHints
    ) {
        self.room = room
        self.section = section
        self.state = state
        self.timeline = timeline
        self.receipts = receipts
        self.accountData = accountData
        self.hints = hints
    }
}

/// Which membership section of the response a room's data came from (DC 6.4 "Section precedence").
package enum MembershipSection: Sendable, Equatable {
    /// `rooms.join`.
    case join
    /// `rooms.invite` with its stripped state.
    case invite(StrippedRoomState)
    /// `rooms.knock` with its stripped state.
    case knock(StrippedRoomState)
    /// `rooms.leave`.
    case leave
}

/// The stripped state of an invite or knock, decoded per item.
package struct StrippedRoomState: Sendable, Equatable {
    /// The events in server order.
    package let events: [Decoded<StrippedStateEvent>]

    /// Stripped state of these events.
    package init(events: [Decoded<StrippedStateEvent>]) {
        self.events = events
    }
}

/// How a room's state section must be applied (spec `sync.yaml` `use_state_after`; DC 6.6).
package enum RoomStateUpdate: Sendable, Equatable {
    /// `state_after` present: replaces the listed keys; timeline state events do not touch state.
    case after(StateBlock, scope: SnapshotScope)
    /// Legacy `state`: state at the start of the timeline, then timeline state events applied in order.
    case beforeThenTimeline(StateBlock, scope: SnapshotScope)
}

/// The state events of one state section, decoded per item.
package struct StateBlock: Sendable, Equatable {
    /// The events in server order; each valid one is a state event of the room.
    package let events: [Decoded<TimelineEvent>]

    /// A block of these events.
    package init(events: [Decoded<TimelineEvent>]) {
        self.events = events
    }
}

/// Whether a state block is a complete snapshot or a delta (DC 6.6 "Deltas never delete").
package enum SnapshotScope: Sendable, Equatable {
    /// Initial sync or `full_state`: complete for the selected types.
    case complete(types: StateTypeSelection)
    /// Incremental: only changed keys; absence says nothing.
    case delta
}

/// Which state a complete snapshot covers: the filter's state types and whether members were lazy-loaded
/// (DC 6.2 filters; a lazy snapshot is complete minus members).
package struct StateTypeSelection: Sendable, Equatable {
    /// The state types the filter requested.
    package let types: StateTypeFilter
    /// Whether member events were lazy-loaded.
    package let members: MemberLoading

    /// A selection from its parts.
    package init(types: StateTypeFilter, members: MemberLoading) {
        self.types = types
        self.members = members
    }
}

/// The state types a filter selects.
package enum StateTypeFilter: Sendable, Equatable {
    /// Every type (no `types` restriction).
    case all
    /// Only these types (the skeleton filter, DC 6.2).
    case listed([EventType])
}

/// Whether a response carries every member event or only lazily loaded ones.
package enum MemberLoading: Sendable, Equatable {
    /// Every member event of the selected state.
    case complete
    /// `lazy_load_members`: only members the server chose to send.
    case lazy
}

/// A timeline batch with what is known about its continuity (DC 6.4). `limited` is consumed in exactly one
/// place, the merge (DC 7.3), where it becomes `ContinuityEvidence`.
package struct TimelineBatch: Sendable, Equatable {
    /// Events oldest first, each decoded per item.
    package let events: [Decoded<TimelineEvent>]
    /// `limited` as sent (a hint, never proof).
    package let limited: LimitedFlag
    /// `prev_batch`, present iff sent and readable.
    package let prevBatch: PaginationToken?
    /// The timeline limit this batch was requested with.
    package let requestedLimit: TimelineLimit

    /// A batch from its parts.
    package init(events: [Decoded<TimelineEvent>], limited: LimitedFlag, prevBatch: PaginationToken?, requestedLimit: TimelineLimit) {
        self.events = events
        self.limited = limited
        self.prevBatch = prevBatch
        self.requestedLimit = requestedLimit
    }
}

/// A timeline limit of a filter: a positive event count (DC 6.2 uses 20, the skeleton 1).
package struct TimelineLimit: Sendable, Hashable, Comparable {
    /// The number of events.
    package let count: Int

    /// Validates a positive limit.
    package init(_ count: Int) throws(TimelineLimitError) {
        guard count > 0 else {
            throw .notPositive(count)
        }
        self.count = count
    }

    /// Orders by count.
    package static func < (lhs: TimelineLimit, rhs: TimelineLimit) -> Bool {
        lhs.count < rhs.count
    }
}

/// Why a timeline limit was refused.
package enum TimelineLimitError: Error, Sendable, Equatable {
    /// The limit was zero or negative.
    case notPositive(Int)
}
