internal import FabricCore
internal import FabricJSON
internal import FabricStore

/// The own-join term of a read position: the newest own join transition placed in the main sequence
/// (DC 9.1, 11.3; round 2: R2-NOTIFICATIONS-01).
///
/// The search starts at the user's current member event (`room_state`) and follows `unsigned.replaces_state`
/// back through profile changes. An own join event is a transition when the previous own membership was not
/// `join`, read from `unsigned.prev_content`, else from the replaced own member event when the store holds
/// it; a join it cannot classify ends the search with no term, as does a transition that is not placed in
/// main. Each step is a point lookup, so the cost is the number of own profile changes since the join.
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
        var event = OwnMemberEvent(nid: current.event, raw: current.raw)
        for _ in 0..<maximumSteps {
            guard event.membership == .join else {
                return .absent
            }
            switch try event.classify(in: store) {
            case .transition:
                guard let slot = try store.query(UnreadEventSlotQuery.ofEvent, event.nid).first, slot.sequence == main else {
                    return .absent
                }
                return .at(key: slot.key, event: event.nid)
            case .profileChange(let previous):
                event = previous
            case .unclassified:
                return .absent
            }
        }
        return .absent
    }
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
    func classify<Store: UnreadReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> JoinKind {
        switch previousMembership {
        case .some(.other):
            return .transition
        case .some(.join):
            return try replaced(in: store).map(JoinKind.profileChange) ?? .unclassified
        case .none:
            guard let previous = try replaced(in: store) else {
                return .unclassified
            }
            return previous.membership == .join ? .profileChange(previous) : .transition
        }
    }

    /// The own member event this one replaced, when the store holds it.
    private func replaced<Store: UnreadReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> OwnMemberEvent? {
        guard let replaces, case .interned(let reference) = try store.lookup(replaces),
            let raw = try store.query(EventRawQuery.ofEvent, reference.nid).first
        else {
            return nil
        }
        return OwnMemberEvent(nid: reference.nid, raw: raw)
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
