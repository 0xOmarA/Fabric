internal import FabricCore
internal import FabricJSON
internal import FabricStore

/// The own-join term of a read position: the newest own join transition placed in the main sequence
/// (DC 9.1, 11.3; round 2: R2-NOTIFICATIONS-01).
///
/// The search starts at the user's current member event (`room_state`) and follows `unsigned.replaces_state`
/// back through profile changes. An own join event is a transition when the previous own membership was not
/// `join`, read from `unsigned.prev_content`, else from the replaced own member event when the store holds
/// it, else from the own member event placed right before it with no gap between (`AdjacentOwnMember`), else from the
/// own member event of its batch's legacy state block (`BatchStartOwnMember`; both for a server that leaves both
/// unsigned fields out); a transition that is not placed in main ends the search with no term. Each step is a point lookup, so
/// the cost is the number of own profile changes since the join.
///
/// When the chain reaches an own join event neither source classifies, the term is the newest own join event
/// placed in main that classifies as a transition, and absent when there is none (DC 11.3): dropping the term
/// instead would leave the events between an earlier transition and the first own receipt counted and
/// notified. That fallback reads the user's own member events placed in main, newest first.
enum JoinTerm: Sendable, Equatable {
    /// No own join transition is placed in main.
    case absent
    /// The transition's key and event.
    case at(key: OrderKey, event: EventNid)

    /// Own member events followed at most, so a corrupt cycle of `replaces_state` cannot loop.
    private static let maximumSteps = 64

    /// The term for `account` in `room`, whose main sequence is `main`.
    static func resolve<Store: UnreadReading & ~Copyable>(
        room: RoomNid, account: UserId, main: SequenceID, in store: borrowing Store
    ) throws(StoreFailure) -> JoinTerm {
        guard let current = try store.query(StateContentQuery.byKey, Parameters(room, StateTypes.member, account.rawValue)).first else {
            return .absent
        }
        switch try followChain(from: OwnMemberEvent(nid: current.event, raw: current.raw), room: room, account: account, main: main, in: store) {
        case .decided(let term):
            return term
        case .unclassifiedJoin:
            return try newestPlacedTransition(room: room, account: account, main: main, in: store)
        }
    }

    /// Follows `replaces_state` from `current` through profile changes to the join it started from.
    private static func followChain<Store: UnreadReading & ~Copyable>(
        from current: OwnMemberEvent, room: RoomNid, account: UserId, main: SequenceID, in store: borrowing Store
    ) throws(StoreFailure) -> ChainEnd {
        var event = current
        for _ in 0..<maximumSteps {
            guard event.membership == .join else {
                return .decided(.absent)
            }
            switch try event.classify(room: room, account: account, in: store) {
            case .transition:
                guard let slot = try store.query(UnreadEventSlotQuery.ofEvent, event.nid).first, slot.sequence == main else {
                    return .decided(.absent)
                }
                return .decided(.at(key: slot.key, event: event.nid))
            case .profileChange(let previous):
                event = previous
            case .unclassified:
                return .unclassifiedJoin
            }
        }
        return .decided(.absent)
    }

    /// The newest own join event placed in main that classifies as a transition, skipping profile changes and
    /// joins that cannot be classified.
    private static func newestPlacedTransition<Store: UnreadReading & ~Copyable>(
        room: RoomNid, account: UserId, main: SequenceID, in store: borrowing Store
    ) throws(StoreFailure) -> JoinTerm {
        for row in try store.query(OwnPlacedMemberQuery.newestFirst, Parameters(room, account.rawValue, main)) {
            let event = OwnMemberEvent(nid: row.event, raw: row.raw)
            guard event.membership == .join, case .transition = try event.classify(room: room, account: account, in: store) else {
                continue
            }
            return .at(key: row.key, event: row.event)
        }
        return .absent
    }
}

/// Where following an own member chain from the current member event ended.
private enum ChainEnd {
    /// The chain decided the term: a placed transition, or no term (a membership other than `join`, a
    /// transition outside main, or too many steps).
    case decided(JoinTerm)
    /// The chain reached an own join event neither source classifies.
    case unclassifiedJoin
}

/// One own `m.room.member` event read from its stored bytes.
private struct OwnMemberEvent {
    /// The event.
    let nid: EventNid
    /// `content.membership`.
    let membership: MemberEventMembership
    /// `unsigned.prev_content.membership`, when present.
    let previousMembership: MemberEventMembership?
    /// `unsigned.replaces_state`, when present and an event ID.
    let replaces: EventId?

    /// Reads the fields from stored bytes; bytes that do not parse read as an unknown membership.
    init(nid: EventNid, raw: [UInt8]) {
        self.nid = nid
        let root = try? JSONDocument.parse(raw).root
        membership = MemberEventMembership(root?["content"]?["membership"])
        let unsigned = root?["unsigned"]
        previousMembership = unsigned?["prev_content"]?["membership"].map { MemberEventMembership($0) }
        replaces = (try? unsigned?["replaces_state"]?.string()).flatMap { try? EventId($0) }
    }

    /// Whether this join is a transition, a profile change (with the previous own member event), or neither.
    func classify<Store: UnreadReading & ~Copyable>(room: RoomNid, account: UserId, in store: borrowing Store) throws(StoreFailure) -> JoinKind {
        switch previousMembership {
        case .some(.other):
            return .transition
        case .some(.join):
            return try previous(room: room, account: account, in: store).map(JoinKind.profileChange) ?? .unclassified
        case .none:
            guard let previous = try previous(room: room, account: account, in: store) else {
                return .unclassified
            }
            return previous.membership == .join ? .profileChange(previous) : .transition
        }
    }

    /// The own member event this one replaced: the one `replaces_state` names when the store holds it, else the one
    /// placed right before it with no gap between (`AdjacentOwnMember`), else its batch's legacy state block's
    /// (`BatchStartOwnMember`).
    private func previous<Store: UnreadReading & ~Copyable>(room: RoomNid, account: UserId, in store: borrowing Store) throws(StoreFailure)
        -> OwnMemberEvent?
    {
        if let replaces, case .interned(let reference) = try store.lookup(replaces),
            let raw = try store.query(EventRawQuery.ofEvent, reference.nid).first
        {
            return OwnMemberEvent(nid: reference.nid, raw: raw)
        }
        switch try AdjacentOwnMember.before(nid, room: room, account: account, in: store) {
        case .found(let event, let raw): return OwnMemberEvent(nid: event, raw: raw)
        case .unknown: break
        }
        switch try BatchStartOwnMember.of(nid, room: room, account: account, in: store) {
        case .found(let event, let raw): return OwnMemberEvent(nid: event, raw: raw)
        case .unknown: return nil
        }
    }
}

/// What an own join event is (DC 9.1 `OwnJoinKind`), with the previous event of a profile change.
private enum JoinKind {
    /// The previous own membership was not `join`.
    case transition
    /// The previous own membership was `join`; the search continues at that event.
    case profileChange(OwnMemberEvent)
    /// Neither source says.
    case unclassified
}

/// The membership a member event states, as far as the join term cares.
private enum MemberEventMembership: Equatable {
    /// `join`.
    case join
    /// Any other value, or no readable value.
    case other

    /// The membership of a JSON value.
    init(_ view: JSONView?) {
        self = (try? view?.string()) == "join" ? .join : .other
    }
}

/// Reads the stored bytes of one event.
enum EventRawQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT raw FROM event WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per own member event followed.
    var heat: StatementHeat { .hot }
}

/// Reads the user's own member events placed in a main sequence, for the join term's fallback when the
/// newest own join cannot be classified.
enum OwnPlacedMemberQuery: StoreQuery {
    /// Newest first.
    case newestFirst

    /// The room, the user's ID as the state key, and the main sequence.
    typealias Bindings = Parameters<RoomNid, String, SequenceID>
    /// One placed own member event.
    typealias Row = OwnPlacedMemberRow

    /// The SQL; `event_member_key` narrows to the user's own member events and `timeline_item_event` finds each slot,
    /// so the cost is the user's own member events in the room. `CROSS JOIN` keeps them as the outer loop: without it
    /// SQLite walks the whole main sequence newest first to skip the sort, reading every item's event (DC 11.4: a
    /// recount's cost stays bounded by the cap, not by the room's history).
    var sql: StaticString {
        """
        SELECT e.event_nid, ti.order_key, e.raw FROM event AS e
        CROSS JOIN timeline_item AS ti ON ti.event_nid = e.event_nid
        WHERE e.room_nid = ?1 AND e.type = 'm.room.member' AND e.state_key = ?2 AND ti.sequence_id = ?3
        ORDER BY ti.order_key DESC
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per read position whose newest own join is unclassified.
    var heat: StatementHeat { .hot }
}

/// One own member event placed in main, as `OwnPlacedMemberQuery` reads it.
struct OwnPlacedMemberRow: Sendable, SQLRowDecodable {
    /// The event.
    let event: EventNid
    /// Its key in the main sequence.
    let key: OrderKey
    /// Its stored bytes.
    let raw: [UInt8]

    /// Decodes `event_nid, order_key, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.eventNid(0)
        key = try row.orderKey(1)
        raw = try row.blob(2)
    }
}
