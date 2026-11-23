package import FabricCore
package import FabricStore

/// Reads a room's counts for presentation and PN (DC 10.6, 11.3).
///
/// The rows hold the kinds of uncertainty; the gap IDs of a row whose `gap` flag is set are resolved here, from
/// the room's gaps after the scope's read position, so `UnreadUncertaintyCause.gap` names real gaps. Rows
/// without the flag cost one indexed query for the whole room.
///
/// ```swift
/// switch try UnreadRead.counts(of: room, account: account, in: snapshot) {
/// case .counted(let counts): show(counts.total.notify)
/// case .notCounted: showNothing()
/// }
/// ```
package enum UnreadRead {
    /// The counts of `room`; `notCounted` for a room the user is not joined to or the store has not seen.
    package static func counts(of room: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> RoomCountsReading
    {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return .notCounted
        }
        let rows = try snapshot.query(UnreadRowsQuery.ofRoom, nid).map(\.row)
        guard let total = rows.first(where: { $0.scope == .roomTotal }),
            let main = rows.first(where: { $0.scope == .timeline(.main) })
        else {
            return .notCounted
        }
        let resolver = try GapResolver(room: nid, account: account, rows: rows, in: snapshot)
        var threads: [EventNid: ScopeCounts] = [:]
        var allGaps = Set<GapID>()
        for row in rows {
            guard case .timeline(.thread(let root)) = row.scope else {
                continue
            }
            let gaps = try resolver.gaps(of: row, scope: .thread(root: root), in: snapshot)
            allGaps.formUnion(gaps)
            threads[root] = row.counts(gaps: gaps)
        }
        let mainGaps = try resolver.gaps(of: main, scope: .main, in: snapshot)
        allGaps.formUnion(mainGaps)
        return .counted(
            RoomUnreadCounts(
                total: total.counts(gaps: allGaps.sorted()), main: main.counts(gaps: mainGaps), threads: threads,
                markedUnread: total.markedUnread))
    }
}

/// Whether a room has counts.
package enum RoomCountsReading: Sendable, Equatable {
    /// The room's counts.
    case counted(RoomUnreadCounts)
    /// The user is not joined to the room, or the store has not seen it.
    case notCounted
}

/// Finds the gaps after a scope's read position for rows flagged `gap`.
private struct GapResolver {
    /// The walk and gaps, read only when some row needs them.
    let counter: GapContext?

    /// A resolver for `room`; reads nothing unless one of `rows` is flagged `gap`.
    init(room: RoomNid, account: UserId, rows: [UnreadRow], in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        guard rows.contains(where: { $0.flags.contains(.gap) }) else {
            counter = nil
            return
        }
        let walk = try ScopeWalk.prepare(room: room, account: account, markedUnread: .honoured, in: snapshot)
        let gaps = try walk.main.map { sequence throws(StoreFailure) in try snapshot.query(SequenceGapsQuery.all, sequence) } ?? []
        counter = GapContext(walk: walk, gaps: gaps)
    }

    /// The gaps after `scope`'s read position when `row` is flagged `gap`, else none.
    func gaps(of row: UnreadRow, scope: TimelineScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [GapID] {
        guard row.flags.contains(.gap), let counter else {
            return []
        }
        let end = try counter.walk.walk(scope, in: snapshot) { _ throws(StoreFailure) in .continue }
        switch end.position {
        case .beforeEverything: return counter.gaps.map(\.gap)
        case .at(let position): return counter.gaps.filter { $0.key > position.key }.map(\.gap)
        }
    }
}

/// The walk and gaps of one room.
private struct GapContext {
    /// The walk.
    let walk: ScopeWalk
    /// The room's gaps in main.
    let gaps: [GapKeyRow]
}
