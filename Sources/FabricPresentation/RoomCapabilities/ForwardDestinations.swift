package import FabricCore
package import FabricStore
package import FabricSync
internal import Observation

/// The conversations a forwarded message may go to (DESIGN.md 3.8.5): every joined conversation that is not a space where
/// the account may send `m.room.message` on the wire (`RoomCapabilities.send`: `m.room.encrypted` in an encrypted
/// destination, `m.room.message` otherwise). One whose answer is not known yet qualifies, since the copy goes through the
/// send queue like any message and a refusal shows as Not Delivered there [S12]. Forward… and the hover bar's Forward
/// read `reach`, which stops at the first conversation that qualifies; the chooser lists `rooms`.
///
/// ```swift
/// let named = try ForwardDestinations.rooms(of: me, in: snapshot)
/// if try ForwardDestinations.reach(of: me, in: snapshot) == .unreachable { hideForward() }
/// ```
nonisolated package enum ForwardDestinations {
    /// `m.room.message`, the one type Forward… sends; nil only if the identifier rules ever refused the name.
    package static let messageType = try? EventType("m.room.message")

    /// Every conversation a copy may go to, with its name when the store summarised it, in the store's order.
    package static func rooms(of user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [(RoomId, RoomDisplayName?)] {
        guard let type = messageType else {
            return []
        }
        let facts = RoomFacts(account: user)
        var found: [(RoomId, RoomDisplayName?)] = []
        for room in try ConversationMenuReads.joinedRooms(in: snapshot) {
            if case .qualifies(let name) = try destination(room, type: type, facts: facts, in: snapshot) {
                found.append((room, name))
            }
        }
        return found
    }

    /// Whether any conversation qualifies, stopping at the first that does.
    package static func reach(of user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ForwardReach {
        guard let type = messageType else {
            return .unreachable
        }
        let facts = RoomFacts(account: user)
        for room in try ConversationMenuReads.joinedRooms(in: snapshot) {
            if case .qualifies = try destination(room, type: type, facts: facts, in: snapshot) {
                return .reachable
            }
        }
        return .unreachable
    }

    /// Whether the joined `room` is a destination for `type`.
    private static func destination(_ room: RoomId, type: EventType, facts: RoomFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> Destination
    {
        let name: RoomDisplayName?
        switch try RoomSummaryRead.summary(of: room, in: snapshot) {
        case .summarised(let summary) where summary.kind == .space: return .excluded
        case .summarised(let summary): name = summary.displayName
        case .notSummarised: name = nil
        }
        if case .denied = try facts.capabilities(of: room, in: snapshot).send(type) {
            return .excluded
        }
        return .qualifies(name)
    }

    /// One joined room as a destination.
    private enum Destination {
        /// A copy may go there; its summarised name.
        case qualifies(RoomDisplayName?)
        /// A space, or a conversation that refuses the type.
        case excluded
    }
}

/// Whether Forward… has a conversation to send to (DESIGN.md 3.8.5: Forward… and the hover bar's Forward are absent when
/// none qualifies).
nonisolated package enum ForwardReach: Sendable, Equatable {
    /// Not read yet: Forward… is offered, as an unknown answer hides nothing.
    case unknown
    /// At least one conversation qualifies.
    case reachable
    /// None does: Forward… is absent.
    case unreachable
}

/// `ForwardDestinations.reach` for one account, live: it follows the commits that change room state or membership in any
/// room, so joining, leaving or a power change shows at the next frame. A commit that leaves the answer as it was
/// notifies no observer.
///
/// ```swift
/// let forwarding = ForwardReachModel(own: me, reader: pool, feed: feed, scheduler: scheduler)
/// if forwarding.current != .unreachable { menu.offer(.forward) }
/// ```
package final class ForwardReachModel: Observable {
    /// The live query.
    private let query: LiveQuery<ForwardReachDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The answer shown.
    private var stored = ForwardReach.unknown

    /// The reach of the account of `own`.
    package init(own: UserId, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling) {
        query = LiveQuery(definition: ForwardReachDefinition(), parameters: ForwardReachParameters(own: own), reader: reader, feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// The answer now.
    package var current: ForwardReach {
        registrar.access(self, keyPath: \.current)
        return stored
    }

    /// Takes one application of the query: a changed answer is published, an equal one or a failed read keeps what is
    /// shown without notifying.
    private func applied(_ application: QueryApplication<ForwardReach>) {
        guard case .output(let reach, _) = application, reach != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.current) {
            stored = reach
        }
    }
}

/// The reach's live query: room state and membership in any room.
nonisolated package struct ForwardReachDefinition: LiveQueryDefinition {
    /// Room state (the create event, power levels, encryption) and membership.
    package var interest: Set<InputKind> {
        [.roomState, .membership]
    }

    /// Changes in any room concern it.
    package func touches(_ changes: DirtySet, parameters: ForwardReachParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The reach in one snapshot.
    package func read(_ parameters: ForwardReachParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ForwardReach {
        try ForwardDestinations.reach(of: parameters.own, in: snapshot)
    }

    /// The reach as read.
    package func build(_ page: ForwardReach, parameters: ForwardReachParameters, prior: Prior<ForwardReach>) -> ForwardReach {
        page
    }
}

/// Whose reach.
nonisolated package struct ForwardReachParameters: Sendable, Equatable {
    /// The account's user.
    package let own: UserId
}
