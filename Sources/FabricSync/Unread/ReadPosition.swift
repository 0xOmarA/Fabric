package import FabricCore
package import FabricStore

/// The one effective-read-position function, used by counts and by PN's ledger (DC 11.3, PN 1.7.8; attack
/// R1-B12): a notification is withdrawn exactly when its room stops counting it because both ask this type.
///
/// For the main timeline the position is the greatest of: the resolved keys of the user's unthreaded and
/// `main` receipts of types `m.read` and `m.read.private`; the newest own message event in main (sending
/// implies having read up to it); and the own join transition event (never a later profile change, which
/// would cover post-join events). For thread R it is the greatest of the unthreaded and thread-R receipts,
/// the newest own message event in R and the own join transition. Only resolved keys are read, so a receipt
/// naming an older or unplaced event moves nothing (C43), and the position never decreases.
///
/// The own-event term is found by walking the scope newest first down to the receipt and join terms: the
/// walk stops at the first own message event, so its cost is the number of events after the position, the
/// same events counting has to classify anyway.
///
/// ```swift
/// switch try ReadPosition.effective(room: nid, scope: .main, account: account, in: txn) {
/// case .at(let position): withdraw(candidates.filter { $0.order <= position.key })
/// case .beforeEverything: break
/// }
/// ```
package enum ReadPosition {
    /// The effective read position of `scope` in `room` for `account`.
    package static func effective<Store: UnreadReading & ~Copyable>(
        room: RoomNid, scope: TimelineScope, account: UserId, in store: borrowing Store
    ) throws(StoreFailure) -> ReadPositionResult {
        let walk = try ScopeWalk.prepare(room: room, account: account, in: store)
        let end = try walk.walk(scope, in: store) { _ throws(StoreFailure) in .continue }
        return end.position
    }
}

/// Where a scope's read position is.
package enum ReadPositionResult: Sendable, Equatable {
    /// Events with a greater key are unread.
    case at(EffectiveReadPosition)
    /// No term is known: no resolved own receipt, own message or own join; every placed event is after it.
    case beforeEverything
}

/// A read position with the term that set it.
package struct EffectiveReadPosition: Sendable, Equatable {
    /// The main-sequence key of the position; events with a greater key are after it.
    package let key: OrderKey
    /// Which term is the greatest.
    package let term: ReadPositionTerm

    /// A position from its parts.
    package init(key: OrderKey, term: ReadPositionTerm) {
        self.key = key
        self.term = term
    }
}

/// The term that sets a read position (DC 11.3).
package enum ReadPositionTerm: Sendable, Equatable {
    /// An own `m.read` or `m.read.private` receipt (unthreaded or of the scope).
    case receipt
    /// The newest own message event of the scope.
    case ownEvent(EventNid)
    /// The own join transition event.
    case ownJoin(EventNid)
    /// Just before this message, which the room is marked unread from (Mark Unread from Here); read by counts and the New
    /// line only, never by PN's ledger.
    case markedUnread(EventNid)
}

/// Whether a walk reads the boundary of a room marked unread from a message.
enum MarkedUnreadReading: Sendable, Equatable {
    /// Counts and the New line: the boundary lowers the main position.
    case honoured
    /// PN's ledger and eviction: the position never decreases.
    case ignored
}

/// What counts and read positions read through: the writer's transaction or a reader's snapshot. Every
/// formula is generic over it, so `apply`, `rebuild`, `digest` and PN's ledger share one implementation.
package protocol UnreadReading: RelationsReading, RoomStateQuerying, ~Copyable {}

/// The writer's transaction reads counts' inputs, its own writes included.
extension WriteTransaction: UnreadReading {}

/// Reader snapshots read counts' inputs for the audit and for presentation.
extension ReadTransaction: UnreadReading {}
