package import FabricCore
package import FabricStore
internal import FabricWork

/// The unread counts projection (DC 11, backbone 2.3): per room, the counts of the main timeline, of each
/// thread with unread events and of the room total, written to `room_unread` in the transaction that
/// changed their inputs.
///
/// It runs at the `perRoom` stage on `timeline`, `decryption`, `receipts`, `pushRules`, `membership`,
/// `redactions`, `relations` and `accountData` and marks `unreadCounts`. Other users' receipts are not an
/// input (`othersReceipts`), so a busy room's receipt traffic never runs it (attack R1-P5).
///
/// `apply` is incremental (DC 11.4). Events placed at the live end of a scope whose read position did not
/// move are classified and added (O(k)), also to a row with a gap or an unloaded own receipt while its flags still
/// hold (`AddableRows`), and a gap appended with them flags every such row; so a new event costs the same whatever
/// the room's unread count. A scope whose position may have moved (an own receipt, an own message, the own join),
/// whose events changed (a late decryption, a redaction, a thread assignment that moved an event) or whose row
/// cannot take a delta (its oldest gap closed, its bootstrap done, a main row the server's counts may floor) is
/// counted again from its read position, walking down to it or to the 1,000th counted event. So is every scope of a
/// room whose timeline changed with no event placed in main, since an eviction's gap or an empty limited batch's gap
/// can lie after a position without any append. Events placed anywhere but the live end, and a write of the room's
/// own member state key (where the own-join term starts), rebuild the room. A
/// push-rule change recounts nothing in the delivering transaction: rooms with unread events get the
/// `rulesChanged` flag and a `recount` job mark (DC 4.2, attack R1-P6). `rebuild` counts every scope from
/// primary data with the same `RoomCounter`, so a rescanned scope equals a rebuilt one.
///
/// `room_unread` keeps no read position, so a moved position is handled by counting the scope again rather
/// than by subtracting the events it covers (the subtraction of DC 11.4 needs the old position). Apart from that
/// walk a recount reads point lookups and, for an own join no unsigned field classifies, the user's own member events
/// (`JoinTerm`), so its cost never grows with the rest of the room's history.
///
/// ```swift
/// let registry = try ProjectionRegistry([RelationsIndex(...), UnreadCounts(account: account, plaintext: payloads)])
/// ```
package struct UnreadCounts: Projection {
    /// `UnreadCounts`.
    package static let name = ProjectionName("UnreadCounts")
    /// Per-room aggregates.
    package static let stage = ProjectionStage.perRoom
    /// The inputs of DC 4.2, with `accountData` for the `m.marked_unread` flag the rows carry.
    package static let inputs: Set<InputKind> = [
        .timeline, .decryption, .receipts, .pushRules, .membership, .unreadHints, .redactions, .relations, .accountData,
    ]
    /// Unread and highlight counts.
    package static let output = InputKind.unreadCounts

    /// The account whose counts these are.
    let account: UserId
    /// Decrypted payloads of encrypted events.
    let plaintext: any RelationPlaintextSource
    /// The account-wide facts of the transaction being built.
    private let cache = CountingFactsCache()

    /// The projection for `account`, reading decrypted payloads from `plaintext`.
    package init(account: UserId, plaintext: any RelationPlaintextSource) {
        self.account = account
        self.plaintext = plaintext
    }

    /// Updates the rooms the dirty marks touch (DC 11.4).
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let marks = CountMarks(dirty)
        for (room, roomMarks) in marks.rooms.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            try RoomCountUpdate(projection: self, room: room, marks: roomMarks).apply(in: &txn)
        }
        if marks.rules == .changed {
            try flagRulesChanged(in: &txn)
        }
    }

    /// Counts every scope of the scope's room from primary data and replaces its rows.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let room) = scope.room else {
            return
        }
        try rebuildRoom(room, in: &txn)
    }

    /// The digest of the rows `rebuild` would write for the scope's room, compared on what the stored rows record: a
    /// stored row with the `gap` flag but no oldest gap (one a build before the gap bits wrote, before or after this
    /// one) is set against the rebuilt row without its oldest gap, since its counts and flags are what decide, and this
    /// build counts such a row again on its next append. A stored oldest gap is always compared.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        Self.digest(of: try auditRows(scope, from: snapshot).rebuilt)
    }

    /// The rows stored for the scope's room and the rows `digest` sets against them, in stored order: what a finding of
    /// the audit names, since the digests only say that the two differ (the integration scenarios' end-of-scenario
    /// audit, BB-A9). Both are empty for a scope outside a room and for a room the store never interned.
    package func auditRows(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UnreadAuditRows {
        guard case .inside(let room) = scope.room, case .interned(let nid) = try snapshot.lookup(room) else {
            return UnreadAuditRows(stored: [], rebuilt: [])
        }
        let facts = try AccountCountingFacts.read(account: account, in: snapshot)
        let stored = try snapshot.query(UnreadRowsQuery.ofRoom, nid).map(\.row)
        let unkept = Set(stored.filter { $0.flags.contains(.gap) && $0.firstGap == nil }.map(\.scope))
        let rows = try computedRows(room: room, nid: nid, facts: facts, in: snapshot)
        return UnreadAuditRows(
            stored: Self.ordered(stored), rebuilt: Self.ordered(rows.map { unkept.contains($0.scope) ? $0.withoutKeptGap() : $0 }))
    }

    /// The digest of the rows stored for the scope's room.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        guard case .inside(let room) = scope.room, case .interned(let nid) = try snapshot.lookup(room) else {
            return Self.digest(of: [])
        }
        return Self.digest(of: try snapshot.query(UnreadRowsQuery.ofRoom, nid).map(\.row))
    }

    /// Recounts `room` from primary data and replaces its rows: `rebuild`, the recount job and the rooms whose
    /// placements the incremental path cannot add.
    package func rebuildRoom(_ room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        let facts = try cache.facts(account: account, commit: try PendingCommit.read(in: txn), in: txn)
        let rows = try computedRows(room: room, nid: nid, facts: facts, in: txn)
        let writer = UnreadRowWriter(room: room, nid: nid)
        guard !rows.isEmpty else {
            try writer.deleteAll(in: &txn)
            return
        }
        try writer.deleteThreads(in: &txn)
        if !rows.contains(where: { $0.scope == .followedThreads }) {
            // The followed threads count nothing now (an ignored sender's replies, read or deleted ones): their row
            // goes, as the incremental update drops it, or the stored row would outlive what it counted.
            try writer.delete(.followedThreads, in: &txn)
        }
        for row in rows {
            try writer.write(row, in: &txn)
        }
    }

    /// The facts of the transaction building `commit`, read once per commit.
    func facts(commit: CommitSeq, in txn: borrowing WriteTransaction) throws(StoreFailure) -> AccountCountingFacts {
        try cache.facts(account: account, commit: commit, in: txn)
    }

    /// The rows of `room` counted from primary data: none for a room the user is not joined to; otherwise the
    /// main row, a row for every thread that counts something, the total, and the followed threads' row while it counts
    /// something.
    func computedRows<Store: UnreadReading & ~Copyable>(room: RoomId, nid: RoomNid, facts: AccountCountingFacts, in store: borrowing Store)
        throws(StoreFailure) -> [UnreadRow]
    {
        guard let meta = try store.query(UnreadRoomMetaQuery.ofRoom, nid).first, meta.membership == .joined else {
            return []
        }
        let marked = try MarkedUnreadFlag.read(room: nid, in: store)
        let counter = try RoomCounter.prepare(
            room: nid, roomId: room, account: account, facts: facts, plaintext: plaintext, bootstrap: meta.bootstrap, in: store)
        let main = try counter.count(.main, marked: marked, in: store)
        let threads = try store.query(RoomThreadRootsQuery.all, nid).map { root throws(StoreFailure) in
            try counter.count(.thread(root: root), marked: marked, in: store)
        }.filter { !$0.tally.isEmpty }
        let timelines = [main] + threads
        let followed = Set(try store.query(FollowedThreadRootsQuery.ofRoom, nid))
        let followedRow = RoomTotal.followedRow(of: timelines, followed: followed)
        return [RoomTotal.row(of: timelines, followed: followed, marked: marked)] + (followedRow.tally.isEmpty ? [] : [followedRow]) + timelines
    }

    /// Flags every room with unread events `rulesChanged` and queues it for the recount job (DC 4.2).
    private func flagRulesChanged(in txn: inout WriteTransaction) throws(StoreFailure) {
        for nid in try txn.query(UnreadActiveRoomsQuery.withActivity, NoBindings()) {
            guard case .interned(let room) = try txn.identifier(of: nid) else {
                continue
            }
            try txn.execute(UnreadRulesChangedUpdate.room, nid, effect: .changes([.unreadCounts: [.room(room)]]))
            try JobMarks.add(job: UnreadRecountJob.name, item: UnreadRecountJob.item(nid), priority: MarkPriority(0), in: &txn)
        }
    }

    /// The digest of a room's rows, in stored order.
    private static func digest(of rows: [UnreadRow]) -> ProjectionDigest {
        var digester = ProjectionDigester()
        for row in ordered(rows) {
            row.digest(into: &digester)
        }
        return digester.finish()
    }

    /// A room's rows in stored order: by scope code, then by thread root.
    private static func ordered(_ rows: [UnreadRow]) -> [UnreadRow] {
        rows.sorted(by: { ($0.scope.code.rawValue, $0.scope.rootValue) < ($1.scope.code.rawValue, $1.scope.rootValue) })
    }
}

/// One room's stored count rows and the rows a rebuild sets against them (`UnreadCounts.auditRows`), each in stored
/// order, so a mismatch the audit reports names the columns that differ.
package struct UnreadAuditRows: Sendable, Hashable {
    /// The rows `room_unread` holds.
    package let stored: [UnreadRow]
    /// The rows a rebuild from primary data writes, as the audit's digest compares them.
    package let rebuilt: [UnreadRow]
}

/// Writes the rows of one room, marking `unreadCounts` at the room for each write.
struct UnreadRowWriter {
    /// The room.
    let room: RoomId
    /// Its integer.
    let nid: RoomNid

    /// The effect of every write.
    private var effect: StatementEffect { .changes([.unreadCounts: [.room(room)]]) }

    /// Inserts or replaces `row`.
    func write(_ row: UnreadRow, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            UnreadRowUpsert.row,
            Parameters(
                nid, row.scope.code, row.scope.rootValue, Int64(row.tally.unread), Int64(row.tally.notify), Int64(row.tally.highlight),
                StoredCertainty(flags: row.flags, undecryptable: row.tally.undecryptable, firstGap: row.firstGap).value,
                row.markedUnread),
            effect: effect)
    }

    /// Deletes the row of `scope`.
    func delete(_ scope: UnreadScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(UnreadRowDelete.scope, Parameters(nid, scope.code, scope.rootValue), effect: effect)
    }

    /// Deletes every thread row.
    func deleteThreads(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(UnreadRoomRowsDelete.threads, nid, effect: effect)
    }

    /// Deletes every row.
    func deleteAll(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(UnreadRoomRowsDelete.all, nid, effect: effect)
    }
}
