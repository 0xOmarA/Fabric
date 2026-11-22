internal import FabricCore
internal import FabricStore

/// The incremental update of one room's counts for one `UnreadCounts.apply` (DC 11.4).
///
/// It decides, from the room's marks and stored rows, which scopes to count again (`ScopePlan`) and which
/// newly placed events to add; anything it cannot place in either class rebuilds the room. The rules:
/// - an own receipt or read marker changed, or the own join was placed: the main scope and every thread with
///   a row are counted again (positions only move forward, so a thread without a row stays at zero);
/// - an own message was placed: its scope is counted again;
/// - a placed event was decrypted or redacted, or moved into a thread: its scopes are counted again;
/// - a row that cannot take a delta (`AddableRows`: its oldest gap after the position is gone, or its unloaded own
///   receipt's flag or the server's floor may change) sees a timeline change: that scope is counted again;
/// - the timeline changed but no event was placed in main (an eviction's gap, a limited batch holding no event, a
///   page's records): every scope with a row is counted again, since a gap may now lie after its position;
/// - other events placed at the live end in this transaction are classified and added to their scope, a row with a
///   gap or an unloaded own receipt included; a gap appended with them (a limited batch) lies after every read
///   position, so every row not counted again gets the `gap` flag;
/// - events placed elsewhere (a page of older history) that each lie at or before their scope's read position, or
///   below every stored event in a scope whose row is over the cap, the own join not among them, add nothing
///   (`HistoryPage`); rows over the cap have their gap facts taken again, and the other rules still count again what
///   they name, so a page closing a gap after a position or moving an event into a thread is counted;
/// - any other event placed elsewhere (a page straddling or after a position, a page in a room or thread with no
///   position, a fold), a coarse mark, a write of the room's `m.tag` (which decides
///   whether its server notices count, DC 9.9), a write of the room's own member state key (where the join term
///   starts: a member list naming a join a page placed earlier moves every position with no event placed) or a
///   room without rows rebuilds the room.
struct RoomCountUpdate {
    /// The projection, for its account, plaintext source and facts.
    let projection: UnreadCounts
    /// The room.
    let room: RoomId
    /// Its marks.
    let marks: RoomMarks

    /// Applies the update.
    func apply(in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        let writer = UnreadRowWriter(room: room, nid: nid)
        let stored = try txn.query(UnreadRowsQuery.ofRoom, nid).map(\.row)
        let presence = try RoomMetaStore.presence(of: nid, in: txn)
        guard case .known(let meta) = presence, meta.ownMembership == .joined else {
            if !stored.isEmpty {
                try writer.deleteAll(in: &txn)
            }
            return
        }
        let timelines = Dictionary(uniqueKeysWithValues: stored.compactMap { row -> (TimelineScope, UnreadRow)? in
            guard case .timeline(let scope) = row.scope else {
                return nil
            }
            return (scope, row)
        })
        guard let storedMain = timelines[.main], stored.contains(where: { $0.scope == .roomTotal }), !marks.levels.contains(.coarse),
            try !tagsChanged(nid, in: txn), try !markedUnreadChanged(nid, in: txn)
        else {
            try projection.rebuildRoom(room, in: &txn)
            return
        }
        let pending = try PendingCommit.read(in: txn)
        let own: UserNid? =
            switch try txn.lookup(projection.account) {
            case .interned(let user): user
            case .notInterned: nil
            }
        let timelineChanged = marks.levels.contains(.timeline) || !marks.timelineEvents.isEmpty
        let addable = timelineChanged ? try AddableRows.scopes(of: timelines, room: nid, in: txn) : []
        let plan = try RoomCountPlan(
            marks: marks, room: nid, rows: timelines, addable: addable, pending: pending.value, own: own, account: projection.account
        ).decide(in: txn)
        guard case .incremental(let incremental) = plan else {
            try projection.rebuildRoom(room, in: &txn)
            return
        }
        let scopes = incremental.rescan
        let appends = incremental.appends
        let marked = marks.levels.contains(.accountData) ? try MarkedUnreadFlag.read(room: nid, in: txn) : storedMain.markedUnread
        var rows = timelines.mapValues { $0.marked(marked) }
        if let gap = incremental.appendedGap {
            for (scope, row) in rows where !scopes.contains(scope) {
                rows[scope] = row.appending(gap)
            }
        }
        switch Self.need(rescan: scopes.union(incremental.regap), appends: appends, addable: addable) {
        case .nothing:
            break
        case .classification:
            let rules = try UnreadRules.prepare(
                room: nid, roomId: room, account: projection.account, own: own, presence: presence,
                facts: try projection.facts(commit: pending, in: txn), plaintext: projection.plaintext, in: txn)
            for (scope, events) in appends.sorted(by: { $0.key < $1.key }) {
                if let row = rows[scope] {
                    rows[scope] = try added(events, to: row, rules: rules, in: txn)
                }
            }
        case .counting:
            let bootstrap = try txn.query(UnreadRoomMetaQuery.ofRoom, nid).first?.bootstrap ?? .notNeeded
            let counter = try RoomCounter.prepare(
                room: nid, roomId: room, account: projection.account, facts: try projection.facts(commit: pending, in: txn),
                plaintext: projection.plaintext, bootstrap: bootstrap, in: txn)
            for scope in scopes.sorted() {
                rows[scope] = try counter.count(scope, marked: marked, in: txn)
            }
            for scope in incremental.regap.sorted() {
                if let row = rows[scope] {
                    rows[scope] = counter.regapped(row, scope: scope)
                }
            }
            for (scope, events) in appends.sorted(by: { $0.key < $1.key }) where !scopes.contains(scope) {
                guard let row = rows[scope], addable.contains(scope) else {
                    rows[scope] = try counter.count(scope, marked: marked, in: txn)
                    continue
                }
                rows[scope] = try added(events, to: row, rules: counter.rules, in: txn)
            }
        }
        try write(rows, stored: stored, marked: marked, writer: writer, in: &txn)
    }

    /// Whether this transaction wrote the room's `m.tag`: the `m.server_notice` tag decides whether the room's
    /// server notices count (`ServerNoticeRoom`), so the room is counted again rather than adjusted.
    private func tagsChanged(_ nid: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard marks.levels.contains(.accountData) else {
            return false
        }
        return try ServerNoticeRoom.tagWritten(room: nid, in: txn)
    }

    /// Whether this transaction wrote the room's `m.marked_unread`: a flag set from a message, or its clearing, moves the
    /// main read position the counts walk to (`ScopeWalk.marked`), so the room is counted again rather than adjusted.
    private func markedUnreadChanged(_ nid: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard marks.levels.contains(.accountData) else {
            return false
        }
        return try !txn.query(MarkedUnreadWrittenQuery.inPendingCommit, nid).isEmpty
    }

    /// What the update has to read: nothing, the push context for adding events, or everything a recount needs
    /// (a rescan, or an added event whose scope has no row or one that cannot take a delta).
    private static func need(rescan: Set<TimelineScope>, appends: [TimelineScope: [ScopeEvent]], addable: Set<TimelineScope>)
        -> CountingNeed
    {
        let addsToUncertain = appends.keys.contains { !addable.contains($0) }
        switch (rescan.isEmpty && !addsToUncertain, appends.isEmpty) {
        case (false, _): return .counting
        case (true, true): return .nothing
        case (true, false): return .classification
        }
    }

    /// `events` added to `row`, a row that takes deltas (`AddableRows`): its gap and unloaded-receipt flags hold as
    /// they are, and the cap and undecryptable events are kept by adding.
    private func added(_ events: [ScopeEvent], to row: UnreadRow, rules: UnreadRules, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> UnreadRow
    {
        var tally = row.tally
        var flags = row.flags
        for event in events {
            guard case .counted(let counted) = try rules.counts(event, in: txn) else {
                continue
            }
            if tally.unread < RoomCounter.cap, !flags.contains(.capped) {
                tally.add(counted)
            } else {
                flags.insert(.capped)
                tally.addBeyondCap(counted)
            }
        }
        if tally.undecryptable > 0 {
            flags.insert(.undecryptable)
        }
        return UnreadRow(scope: row.scope, tally: tally, flags: flags, markedUnread: row.markedUnread, firstGap: row.firstGap)
    }

    /// Writes the rows that changed, drops thread rows that count nothing, and writes the total and the followed threads'
    /// row, which is dropped too while it counts nothing.
    private func write(
        _ rows: [TimelineScope: UnreadRow], stored: [UnreadRow], marked: MarkedUnread, writer: UnreadRowWriter,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let before = Dictionary(uniqueKeysWithValues: stored.map { ($0.scope, $0) })
        var kept: [UnreadRow] = []
        for (scope, row) in rows.sorted(by: { $0.key < $1.key }) {
            switch (scope, row.tally.isEmpty) {
            case (.thread, true):
                if before[row.scope] != nil {
                    try writer.delete(row.scope, in: &txn)
                }
            case (.thread, false), (.main, _):
                kept.append(row)
                if before[row.scope] != row {
                    try writer.write(row, in: &txn)
                }
            }
        }
        let followed = Set(try txn.query(FollowedThreadRootsQuery.ofRoom, writer.nid))
        let total = RoomTotal.row(of: kept, followed: followed, marked: marked)
        if before[.roomTotal] != total {
            try writer.write(total, in: &txn)
        }
        let followedRow = RoomTotal.followedRow(of: kept, followed: followed)
        if followedRow.tally.isEmpty {
            if before[.followedThreads] != nil {
                try writer.delete(.followedThreads, in: &txn)
            }
        } else if before[.followedThreads] != followedRow {
            try writer.write(followedRow, in: &txn)
        }
    }
}

/// What a room's update has to read.
enum CountingNeed {
    /// Nothing changes but the marked-unread flag.
    case nothing
    /// Events are added to certain rows: only the push context.
    case classification
    /// A scope is counted again.
    case counting
}

/// What one room's update does.
enum ScopePlan {
    /// Count some scopes again and add events to the others.
    case incremental(IncrementalPlan)
    /// Rebuild the room.
    case rebuild
}

/// The incremental update of one room.
struct IncrementalPlan {
    /// The scopes counted again.
    let rescan: Set<TimelineScope>
    /// The events placed at the live end, by scope, added to the scopes not counted again.
    let appends: [TimelineScope: [ScopeEvent]]
    /// The oldest gap appended at the live end with them, which every row not counted again now has after its
    /// position.
    let appendedGap: GapID?
    /// The rows over the cap a page of older history left uncounted, not counted again, whose gap facts are taken again
    /// (`HistoryPage`).
    let regap: Set<TimelineScope>
}

/// Whether the room's `m.marked_unread` was written in the pending commit.
private enum MarkedUnreadWrittenQuery: StoreQuery {
    /// By room, against the pending commit.
    case inPendingCommit

    /// The room.
    typealias Bindings = RoomNid
    /// A row exists when the document was written in the pending commit.
    typealias Row = Int64

    /// The SQL; every writer of room account data stamps `updated_commit` with the pending commit.
    var sql: StaticString {
        """
        SELECT 1 FROM account_data
        WHERE scope = 2 AND room_nid = ? AND type = 'm.marked_unread' AND updated_commit = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per counted room with an account-data mark.
    var heat: StatementHeat { .hot }
}
