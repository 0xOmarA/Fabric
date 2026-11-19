internal import FabricCore
package import FabricStore

/// One `room_unread` row as the projection writes it and readers decode it (DC 3.5, 11.3).
///
/// The row stores counts and the kinds of uncertainty, not the gap IDs: `certainty` is a bitset of
/// `CertaintyFlag` with the number of undecryptable counted events above it and, for a timeline row with a gap, the
/// oldest gap after the read position above that (`StoredCertainty`). Readers that need the gaps themselves resolve
/// them from the timeline (`UnreadRead`); the projection keeps the oldest one so a later transaction can tell, by one
/// seek of that gap, that the row still has a gap without finding the read position again (DC 11.4).
package struct UnreadRow: Sendable, Hashable, CustomStringConvertible {
    /// The scope the row covers.
    package let scope: UnreadScope
    /// The counts.
    let tally: ScopeTally
    /// The kinds of uncertainty that hold.
    let flags: Set<CertaintyFlag>
    /// The room's `m.marked_unread` flag, copied onto every row of the room.
    package let markedUnread: MarkedUnread
    /// The oldest gap of main after the read position the counts were computed from (after the receipt and join
    /// terms for a row over the cap, whose walk stopped before the position), when the row has the `gap` flag and the
    /// gap's ID fits the stored column; `nil` on the room total and on rows a build before it wrote.
    let firstGap: GapID?

    /// A row from its parts.
    init(scope: UnreadScope, tally: ScopeTally, flags: Set<CertaintyFlag>, markedUnread: MarkedUnread, firstGap: GapID?) {
        self.scope = scope
        self.tally = tally
        self.flags = flags
        self.markedUnread = markedUnread
        self.firstGap = flags.contains(.gap) ? firstGap.flatMap(StoredCertainty.storable) : nil
    }

    /// The same row with another marked-unread flag.
    func marked(_ flag: MarkedUnread) -> UnreadRow {
        UnreadRow(scope: scope, tally: tally, flags: flags, markedUnread: flag, firstGap: firstGap)
    }

    /// The part of a thread row the room's total takes (`RoomTotal`): its replies that mention the user, each counted,
    /// notifying and highlighting; its gap and receipt uncertainty kept, not the undecryptable count, since a reply
    /// known to mention the user was read.
    var mentionsOnly: UnreadRow {
        let mentions = tally.highlight
        return UnreadRow(
            scope: scope, tally: ScopeTally(unread: mentions, notify: mentions, highlight: mentions, undecryptable: 0),
            flags: flags.subtracting([.undecryptable]), markedUnread: markedUnread, firstGap: firstGap)
    }

    /// The same row without its oldest gap after the position, as a build before the gap bits stores it.
    func withoutKeptGap() -> UnreadRow {
        UnreadRow(scope: scope, tally: tally, flags: flags, markedUnread: markedUnread, firstGap: nil)
    }

    /// The same row after a gap was appended at the live end, after every read position: a row without a gap now has
    /// this one as its oldest; a row with one keeps its older gap.
    func appending(_ gap: GapID) -> UnreadRow {
        guard !flags.contains(.gap) else {
            return self
        }
        return UnreadRow(scope: scope, tally: tally, flags: flags.union([.gap]), markedUnread: markedUnread, firstGap: gap)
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

    /// Every column the row stores, for an audit finding that names how stored rows differ from their rebuild
    /// (`UnreadAuditRows`): a digest says only that they differ.
    package var description: String {
        let names = CertaintyFlag.allCases.filter { flags.contains($0) }.map { String(describing: $0) }.joined(separator: ",")
        let gap = firstGap.map { String($0.value) } ?? "none"
        return "\(scope.auditName): unread \(tally.unread), notify \(tally.notify), highlight \(tally.highlight), "
            + "undecryptable \(tally.undecryptable), flags [\(names)], firstGap \(gap), marked \(markedUnread)"
    }

    /// What the projection audit compares. Over the cap, notify, highlight and the undecryptable count are
    /// lower bounds whose values depend on the order the events arrived in (the incremental path keeps adding
    /// to them, a rescan counts only the newest 1,000), so only the facts every path agrees on are digested; the
    /// oldest gap of a row over the cap is left out too, since the rescan finds it after the receipt and join terms
    /// while a row that reached the cap by adding keeps the one after its whole position.
    func digest(into digester: inout ProjectionDigester) {
        digester.add(scope.code.rawValue)
        digester.add(scope.rootValue)
        digester.add(Int64(tally.unread))
        digester.add(markedUnread.rawValue)
        if flags.contains(.capped) {
            digester.add(StoredCertainty(flags: flags.subtracting([.undecryptable]), undecryptable: 0, firstGap: nil).value)
        } else {
            digester.add(Int64(tally.notify))
            digester.add(Int64(tally.highlight))
            digester.add(StoredCertainty(flags: flags, undecryptable: tally.undecryptable, firstGap: firstGap).value)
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

/// The encoding of `room_unread.certainty`: the flags in the low byte, the undecryptable count in the next three
/// bytes and the row's oldest gap after its read position in bits 32 to 62, so `0` still means exact and the value
/// stays positive (DC 3.5). The count saturates at 2^24 - 1; a gap ID of 2^31 or more is not stored (the row then
/// counts as one whose gap is unknown). A build before the gap bits reads the flags and the count unchanged.
struct StoredCertainty: Sendable, Equatable {
    /// The stored integer.
    let value: Int64

    /// The bits of the low byte that name flags.
    private static let flagMask: Int64 = 0xFF
    /// The largest undecryptable count stored.
    private static let maximumCount: Int64 = 0xFF_FFFF
    /// The largest gap ID stored.
    private static let maximumGap: Int64 = 0x7FFF_FFFF

    /// The encoding of `flags`, `undecryptable` and `firstGap`.
    init(flags: Set<CertaintyFlag>, undecryptable: Int, firstGap: GapID?) {
        let bits = flags.reduce(Int64(0)) { $0 | $1.rawValue }
        let count = min(Int64(clamping: undecryptable), Self.maximumCount)
        let gap = firstGap.flatMap(Self.storable)?.value ?? 0
        value = bits | (count << 8) | (gap << 32)
    }

    /// `gap` when its ID fits the stored bits.
    static func storable(_ gap: GapID) -> GapID? {
        gap.value <= maximumGap ? gap : nil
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

    /// The oldest gap after the read position, when stored.
    var firstGap: GapID? { try? GapID((value >> 32) & Self.maximumGap) }
}

/// Persisted parts of a scope.
extension UnreadScope {
    /// The `room_unread.thread` code.
    var code: UnreadScopeKind {
        switch self {
        case .roomTotal: .roomTotal
        case .followedThreads: .followedThreads
        case .timeline(.main): .main
        case .timeline(.thread): .thread
        }
    }

    /// How an audit finding names the scope: `total`, `main` or `thread <root integer>`.
    var auditName: String {
        switch self {
        case .roomTotal: "total"
        case .followedThreads: "followed threads"
        case .timeline(.main): "main"
        case .timeline(.thread(let root)): "thread \(root.value)"
        }
    }

    /// The `room_unread.root_nid` value: the root for a thread, the `-1` placeholder otherwise (DC 3.5).
    var rootValue: Int64 {
        switch self {
        case .roomTotal, .followedThreads, .timeline(.main): -1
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
            case .followedThreads: .followedThreads
            case .main: .timeline(.main)
            case .thread: .timeline(.thread(root: try cursor.eventNid(1)))
            }
        let certainty = StoredCertainty(stored: try cursor.int64(5))
        let tally = ScopeTally(
            unread: Int(try cursor.int64(2)), notify: Int(try cursor.int64(3)), highlight: Int(try cursor.int64(4)),
            undecryptable: certainty.undecryptable)
        row = UnreadRow(
            scope: scope, tally: tally, flags: try certainty.flags(), markedUnread: try cursor.code(MarkedUnread.self, 6),
            firstGap: certainty.firstGap)
    }
}
