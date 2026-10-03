internal import FabricCore
internal import FabricStore

/// The walk behind `ReadPosition` and counting: a scope's placed events newest first, down to the read
/// position (DC 11.3).
///
/// The receipt and join terms are known before the walk (`bound(for:)`); the own-message term is found by the
/// walk itself, which stops at the first own message event of the scope or at the first event at or below the
/// bound. Every event the walk passes before stopping is after the position and is handed to the visitor, so
/// counting classifies exactly the events after the position, by the same stopping rule the ledger reads
/// (attack R1-B12).
struct ScopeWalk: Sendable {
    /// The room.
    let room: RoomNid
    /// The room's main sequence, when one exists.
    let main: SequenceID?
    /// The account's user, when the store has interned it (otherwise nothing is the user's own).
    let own: UserNid?
    /// The user's own read receipts of the room.
    let receipts: [OwnReceiptKeyRow]
    /// The own join transition term.
    let join: JoinTerm

    /// Reads the terms known before walking: the main sequence, the own receipts and the own join term.
    static func prepare<Store: UnreadReading & ~Copyable>(room: RoomNid, account: UserId, in store: borrowing Store)
        throws(StoreFailure) -> ScopeWalk
    {
        let main = try store.query(MainSequenceQuery.ofRoom, room).first?.sequence
        let own: UserNid? =
            switch try store.lookup(account) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        let receipts = try own.map { user throws(StoreFailure) in try store.query(OwnReadReceiptsQuery.ofRoom, Parameters(room, user)) } ?? []
        let join = try main.map { sequence throws(StoreFailure) in
            try JoinTerm.resolve(room: room, account: account, main: sequence, in: store)
        } ?? .absent
        return ScopeWalk(room: room, main: main, own: own, receipts: receipts, join: join)
    }

    /// Whether the user has any own read receipt row for `scope`, resolved or not (the `ownReceiptUnknown`
    /// cause is about rows the store has not loaded at all).
    func hasReceipt(for scope: TimelineScope) -> Bool {
        receipts.contains { $0.thread.covers(scope) }
    }

    /// The greatest of the receipt and join terms of `scope`.
    func bound(for scope: TimelineScope) -> EffectiveReadPosition? {
        let receipt = receipts.filter { $0.thread.covers(scope) }.compactMap(\.resolved).max()
            .map { EffectiveReadPosition(key: $0, term: .receipt) }
        let joined: EffectiveReadPosition? =
            switch join {
            case .absent: nil
            case .at(let key, let event): EffectiveReadPosition(key: key, term: .ownJoin(event))
            }
        switch (receipt, joined) {
        case (.some(let receipt), .some(let joined)): return joined.key > receipt.key ? joined : receipt
        case (.some(let only), .none), (.none, .some(let only)): return only
        case (.none, .none): return nil
        }
    }

    /// Walks `scope` newest first, handing every event after the read position to `visit`.
    func walk<Store: UnreadReading & ~Copyable>(
        _ scope: TimelineScope, in store: borrowing Store, visit: (ScopeEvent) throws(StoreFailure) -> WalkStep
    ) throws(StoreFailure) -> WalkEnd {
        let bound = bound(for: scope)
        let fallback: ReadPositionResult = bound.map(ReadPositionResult.at) ?? .beforeEverything
        guard let main else {
            return .positioned(fallback)
        }
        switch scope {
        case .main:
            var page = try store.query(MainItemsNewestQuery.page, main)
            while true {
                for item in page {
                    guard case .event(let event) = item.content, event.thread == .main else {
                        continue
                    }
                    if let outcome = try step(event, bound: bound, fallback: fallback, visit: visit) {
                        return outcome
                    }
                }
                guard let last = page.last, page.count == MainItemsNewestQuery.pageSize else {
                    return .positioned(fallback)
                }
                page = try store.query(MainItemsBeforeQuery.page, Parameters(main, last.key))
            }
        case .thread(let root):
            for item in try store.query(ThreadEventsNewestQuery.all, Parameters(root, main)) {
                guard case .event(let event) = item.content else {
                    continue
                }
                if let outcome = try step(event, bound: bound, fallback: fallback, visit: visit) {
                    return outcome
                }
            }
            return .positioned(fallback)
        }
    }

    /// One event of the walk: the position when the event is at or below the bound or is an own message,
    /// otherwise the visitor's decision.
    private func step(
        _ event: ScopeEvent, bound: EffectiveReadPosition?, fallback: ReadPositionResult,
        visit: (ScopeEvent) throws(StoreFailure) -> WalkStep
    ) throws(StoreFailure) -> WalkEnd? {
        if let bound, event.key <= bound.key {
            return .positioned(.at(bound))
        }
        if event.sender == own, event.category == .message {
            return .positioned(.at(EffectiveReadPosition(key: event.key, term: .ownEvent(event.nid))))
        }
        switch try visit(event) {
        case .continue: return nil
        case .stop: return .stoppedEarly(lowerBound: fallback)
        }
    }
}

/// Whether a walk goes on.
enum WalkStep: Sendable, Equatable {
    /// Hand the next event over.
    case `continue`
    /// Stop here (the counting cap).
    case stop
}

/// How a walk ended.
enum WalkEnd: Sendable, Equatable {
    /// The walk reached the read position (or ran out of events, leaving the bound).
    case positioned(ReadPositionResult)
    /// The visitor stopped first; the position lies at or below the last event handed over and at or above
    /// `lowerBound`.
    case stoppedEarly(lowerBound: ReadPositionResult)

    /// The position, or the best lower bound of it when the walk stopped early.
    var position: ReadPositionResult {
        switch self {
        case .positioned(let position), .stoppedEarly(let position): position
        }
    }
}
