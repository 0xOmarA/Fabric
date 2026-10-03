internal import FabricCore
package import FabricStore

/// One `room_unread` row as the projection writes it and readers decode it (DC 3.5, 11.3).
///
/// The row stores counts and the kinds of uncertainty, not the gap IDs: `certainty` is a bitset of
/// `CertaintyFlag` with the number of undecryptable counted events above it (`StoredCertainty`). Readers that
/// need the gaps themselves resolve them from the timeline (`UnreadRead`).
package struct UnreadRow: Sendable, Equatable {
    /// The scope the row covers.
    package let scope: UnreadScope
    /// The counts.
    let tally: ScopeTally
    /// The kinds of uncertainty that hold.
    let flags: Set<CertaintyFlag>
    /// The room's `m.marked_unread` flag, copied onto every row of the room.
    package let markedUnread: MarkedUnread

    /// A row from its parts.
    init(scope: UnreadScope, tally: ScopeTally, flags: Set<CertaintyFlag>, markedUnread: MarkedUnread) {
        self.scope = scope
        self.tally = tally
        self.flags = flags
        self.markedUnread = markedUnread
    }

    /// Whether events added at the live end can be added to the row as stored: no gap and no unloaded own
    /// receipt, whose resolution needs a recount (the cap and undecryptable events are kept by adding).
    var isCertainBesidesCap: Bool {
        flags.isDisjoint(with: [.gap, .ownReceiptUnknown])
    }

    /// The same row with another marked-unread flag.
    func marked(_ flag: MarkedUnread) -> UnreadRow {
        UnreadRow(scope: scope, tally: tally, flags: flags, markedUnread: flag)
    }

    /// The domain counts, with the gaps that lie after the scope's read position.
    func counts(gaps: [GapID]) -> ScopeCounts {
        var causes = Set<UnreadUncertaintyCause>()
        if flags.contains(.gap) {
            causes.formUnion(gaps.map(UnreadUncertaintyCause.gap))
        }
        if flags.contains(.ownReceiptUnknown) {
            causes.insert(.ownReceiptUnknown)
        }
        if flags.contains(.undecryptable) {
            causes.insert(.undecryptable(count: tally.undecryptable))
        }
        if flags.contains(.rulesChanged) {
            causes.insert(.rulesChanged)
        }
        let lowerBound = !causes.isEmpty || flags.contains(.capped) || flags.contains(.gap)
        func count(_ value: Int) -> UnreadCount {
            lowerBound ? .atLeast(value, UnreadUncertainty(causes: causes)) : .exact(value)
        }
        return ScopeCounts(unread: count(tally.unread), notify: count(tally.notify), highlight: count(tally.highlight))
    }

    /// What the projection audit compares. Over the cap, notify, highlight and the undecryptable count are
    /// lower bounds whose values depend on the order the events arrived in (the incremental path keeps adding
    /// to them, a rescan counts only the newest 1,000), so only the facts every path agrees on are digested.
    func digest(into digester: inout ProjectionDigester) {
        digester.add(scope.code.rawValue)
        digester.add(scope.rootValue)
        digester.add(Int64(tally.unread))
        digester.add(markedUnread.rawValue)
        if flags.contains(.capped) {
            digester.add(StoredCertainty(flags: flags.subtracting([.undecryptable]), undecryptable: 0).value)
        } else {
            digester.add(Int64(tally.notify))
            digester.add(Int64(tally.highlight))
            digester.add(StoredCertainty(flags: flags, undecryptable: tally.undecryptable).value)
        }
    }
}

/// A kind of uncertainty recorded in `room_unread.certainty` (DC 3.5 "bitset of UnreadUncertaintyCause").
enum CertaintyFlag: Int64, Sendable, Hashable, CaseIterable {
    /// A gap lies after the read position.
    case gap = 1
    /// The own receipt is not loaded yet.
    case ownReceiptUnknown = 2
    /// Some counted events are undecryptable.
    case undecryptable = 4
    /// Push rules changed and a recount is queued.
    case rulesChanged = 8
    /// More than 1,000 events count; the scan stopped at the cap (DC 11.4).
    case capped = 16
}

/// The encoding of `room_unread.certainty`: the flags in the low byte and the undecryptable count above it,
/// so `0` still means exact (DC 3.5). The count saturates at 2^24 - 1.
struct StoredCertainty: Sendable, Equatable {
    /// The stored integer.
    let value: Int64

    /// The bits of the low byte that name flags.
    private static let flagMask: Int64 = 0xFF
    /// The largest undecryptable count stored.
    private static let maximumCount: Int64 = 0xFF_FFFF

    /// The encoding of `flags` and `undecryptable`.
    init(flags: Set<CertaintyFlag>, undecryptable: Int) {
        let bits = flags.reduce(Int64(0)) { $0 | $1.rawValue }
        let count = min(Int64(clamping: undecryptable), Self.maximumCount)
        value = bits | (count << 8)
    }

    /// A stored integer.
    init(stored: Int64) {
        value = stored
    }

    /// The flags; a bit that names no flag means the row was not written by this projection.
    func flags() throws(StoreFailure) -> Set<CertaintyFlag> {
        let bits = value & Self.flagMask
        let flags = Set(CertaintyFlag.allCases.filter { bits & $0.rawValue != 0 })
        guard flags.reduce(Int64(0), { $0 | $1.rawValue }) == bits, value >= 0 else {
            throw .corruptRow(RowLocation(module: .sync, column: "room_unread.certainty", defect: .outOfRange))
        }
        return flags
    }

    /// The undecryptable count.
    var undecryptable: Int { Int(truncatingIfNeeded: (value >> 8) & Self.maximumCount) }
}

/// Persisted parts of a scope.
extension UnreadScope {
    /// The `room_unread.thread` code.
    var code: UnreadScopeKind {
        switch self {
        case .roomTotal: .roomTotal
        case .timeline(.main): .main
        case .timeline(.thread): .thread
        }
    }

    /// The `room_unread.root_nid` value: the root for a thread, the `-1` placeholder otherwise (DC 3.5).
    var rootValue: Int64 {
        switch self {
        case .roomTotal, .timeline(.main): -1
        case .timeline(.thread(let root)): root.value
        }
    }
}

/// A row as stored, with the room it belongs to.
struct StoredUnreadRow: Sendable, Equatable, SQLRowDecodable {
    /// The row.
    let row: UnreadRow

    /// Decodes `thread, root_nid, unread, notify, highlight, certainty, marked_unread`.
    init(row cursor: borrowing RowCursor) throws(StoreFailure) {
        let scope: UnreadScope =
            switch try cursor.code(UnreadScopeKind.self, 0) {
            case .roomTotal: .roomTotal
            case .main: .timeline(.main)
            case .thread: .timeline(.thread(root: try cursor.eventNid(1)))
            }
        let certainty = StoredCertainty(stored: try cursor.int64(5))
        let tally = ScopeTally(
            unread: Int(try cursor.int64(2)), notify: Int(try cursor.int64(3)), highlight: Int(try cursor.int64(4)),
            undecryptable: certainty.undecryptable)
        row = UnreadRow(scope: scope, tally: tally, flags: try certainty.flags(), markedUnread: try cursor.code(MarkedUnread.self, 6))
    }
}
