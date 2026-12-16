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
    /// The main timeline's position when the room is marked unread from a message (Mark Unread from Here): just before
    /// that message, below the receipts. Only counts and the New line read it (`MarkedUnreadReading.honoured`); PN's
    /// ledger never does, so marking a room unread never notifies again what was read.
    var marked: EffectiveReadPosition? = nil

    /// Reads the terms known before walking: the main sequence, the own receipts and the own join term, and the boundary
    /// of a room marked unread from a message when `markedUnread` is `.honoured`.
    static func prepare<Store: UnreadReading & ~Copyable>(
        room: RoomNid, account: UserId, markedUnread: MarkedUnreadReading = .ignored, in store: borrowing Store
    ) throws(StoreFailure) -> ScopeWalk {
        let main = try store.query(TimelineReadSQL.mainSequence, room).first?.sequence
        let own: UserNid? =
            switch try store.lookup(account) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        let receipts = try own.map { user throws(StoreFailure) in try store.query(UnreadScopeSQL.ownReceipts, Parameters(room, user)) } ?? []
        let join = try main.map { sequence throws(StoreFailure) in
            try JoinTerm.resolve(room: room, account: account, main: sequence, in: store)
        } ?? .absent
        var walk = ScopeWalk(room: room, main: main, own: own, receipts: receipts, join: join)
        if case .honoured = markedUnread, let main {
            walk.marked = try markedPosition(room: room, main: main, in: store)
        }
        return walk
    }

    /// The position just before the message the room is marked unread from: the key of the item before it in main, or
    /// the start of the sequence when it is the oldest stored; nil without a boundary placed in main.
    private static func markedPosition<Store: UnreadReading & ~Copyable>(room: RoomNid, main: SequenceID, in store: borrowing Store)
        throws(StoreFailure) -> EffectiveReadPosition?
    {
        guard let boundary = try MarkedUnreadFlag.boundary(room: room, in: store), case .interned(let reference) = try store.lookup(boundary),
            let slot = try store.query(UnreadScopeSQL.eventSlot, reference.nid).first, slot.sequence == main
        else {
            return nil
        }
        let before = try store.query(UnreadScopeSQL.mainItemsBefore, Parameters(main, slot.key)).first?.key
        return EffectiveReadPosition(key: before ?? OrderKey(major: .min), term: .markedUnread(reference.nid))
    }

    /// Whether the user has any own read receipt row for `scope`, resolved or not (the `ownReceiptUnknown`
    /// cause is about rows the store has not loaded at all).
    func hasReceipt(for scope: TimelineScope) -> Bool {
        receipts.contains { $0.thread.covers(scope) }
    }

    /// The greatest of the receipt and join terms of `scope`; for main in a room marked unread from a message, the
    /// greater of that boundary and the join term instead, so the receipts above it count as unread again.
    func bound(for scope: TimelineScope) -> EffectiveReadPosition? {
        if case .main = scope, let marked {
            guard case .at(let key, let event) = join, key > marked.key else {
                return marked
            }
            return EffectiveReadPosition(key: key, term: .ownJoin(event))
        }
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
        // A room marked unread from a message stays so above the person's own messages: the mark is their explicit word.
        let ownStops = !(scope == .main && marked != nil)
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
                    if let outcome = try step(event, bound: bound, ownStops: ownStops, fallback: fallback, visit: visit) {
                        return outcome
                    }
                }
                guard let last = page.last, page.count == MainItemsNewestQuery.pageSize else {
                    return .positioned(fallback)
                }
                page = try store.query(UnreadScopeSQL.mainItemsBefore, Parameters(main, last.key))
            }
        case .thread(let root):
            for item in try store.query(UnreadScopeSQL.newestThreadEvents, Parameters(root, main)) {
                guard case .event(let event) = item.content else {
                    continue
                }
                if let outcome = try step(event, bound: bound, ownStops: ownStops, fallback: fallback, visit: visit) {
                    return outcome
                }
            }
            return .positioned(fallback)
        }
    }

    /// One event of the walk: the position when the event is at or below the bound or is an own message (unless
    /// `ownStops` is false), otherwise the visitor's decision.
    private func step(
        _ event: ScopeEvent, bound: EffectiveReadPosition?, ownStops: Bool, fallback: ReadPositionResult,
        visit: (ScopeEvent) throws(StoreFailure) -> WalkStep
    ) throws(StoreFailure) -> WalkEnd? {
        if let bound, event.key <= bound.key {
            return .positioned(.at(bound))
        }
        if ownStops, event.sender == own, event.category == .message {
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
