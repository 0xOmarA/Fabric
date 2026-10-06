internal import FabricCore
internal import FabricStore
internal import os

/// Maintains `people_tri` and `people_word` (DC 14.6): one row per user who is joined to a room the account has
/// joined, holding the user's distinct display names in those rooms and the user ID. DM partners are members of
/// their DM rooms, so they are covered too.
enum PeopleDirectory {
    /// Members refreshed per job chunk.
    static let membersPerChunk = 200

    /// Rewrites `user`'s row, or removes it when the user shares no joined room with the account any more.
    static func refresh(_ user: UserNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(PeopleDelete.trigram, user, effect: .bookkeeping)
        try txn.execute(PeopleDelete.word, user, effect: .bookkeeping)
        let rows = try txn.query(JoinedNamesQuery.ofUser, user)
        guard !rows.isEmpty, case .interned(let userId) = try txn.identifier(of: user) else {
            return
        }
        var seen = Set<String>()
        let names = rows.compactMap(\.name).filter { seen.insert($0).inserted }.sorted().joined(separator: "\n")
        let values = Parameters(user, names, userId.rawValue)
        try txn.execute(PeopleWrite.insertTrigram, values, effect: .bookkeeping)
        try txn.execute(PeopleWrite.insertWord, values, effect: .bookkeeping)
    }

    /// Refreshes the next chunk of `room`'s members after `after`; returns the last member done when more may
    /// remain, nil when the room is done.
    static func refreshMembers(of room: RoomNid, after: UserNid?, in txn: inout WriteTransaction) throws(StoreFailure) -> UserNid? {
        let page = try txn.query(RoomMemberPageQuery.page, Parameters(room, after?.value ?? 0, Int64(membersPerChunk)))
        for user in page {
            try refresh(user, in: &txn)
        }
        return page.count == membersPerChunk ? page.last : nil
    }
}

/// Applies the directory part of `SearchIndex.apply`: the room rows of rooms whose summary, membership or state
/// changed, and the people rows of members whose membership changed in this commit.
///
/// A room row is a handful of indexed reads, so it is refreshed inline. People rows change with members: up to
/// `inlineMembers` changed members are refreshed inline, more (a large join applied in state parts, DC 6.4) and
/// any change of the account's own membership (which changes every member's shared rooms) become one job mark
/// that refreshes the room's members in chunks.
///
/// The directory writes run inside a savepoint. When a statement on a directory table fails with
/// `SQLITE_CORRUPT_VTAB` (D15), the savepoint rolls back, the directory writes are skipped and the directory
/// rebuild is requested in this transaction, so the write that carried the marks commits and only room and
/// people search degrade (DC failure table); the rebuild recomputes every row from room state, the skipped
/// ones included.
enum DirectoryMaintenance {
    /// Changed members refreshed inline per room.
    static let inlineMembers = 200

    /// The directory work of one transaction's marks.
    static func apply(_ dirty: DirtySet, ownUser: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let work = DirectoryWork(dirty)
        guard !work.isEmpty else {
            return
        }
        try degradingOnDamage(in: &txn) { inner throws(StoreFailure) in
            for roomId in work.rooms {
                guard case .interned(let room) = try inner.lookup(roomId) else {
                    continue
                }
                try RoomDirectory.refresh(room, in: &inner)
            }
            try refreshPeople(work.memberRooms, ownUser: ownUser, in: &inner)
        }
    }

    /// The room row of `room` (rebuild), degrading like `apply` on directory damage.
    static func refreshRoom(_ room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try degradingOnDamage(in: &txn) { inner throws(StoreFailure) in
            try RoomDirectory.refresh(room, in: &inner)
        }
    }

    /// Runs `body` in a savepoint; on FTS5 damage rolls it back and requests the directory rebuild instead.
    private static func degradingOnDamage(
        in txn: inout WriteTransaction, _ body: (inout WriteTransaction) throws(StoreFailure) -> Void
    ) throws(StoreFailure) {
        do throws(StoreFailure) {
            try txn.isolated(.account, body)
        } catch .corruptProjection(SearchIndex.name) {
            Log.search.error("search directories damaged; their writes skipped and a rebuild requested")
            try SearchVerificationJob.requestRebuild(of: .directories, in: &txn)
        }
    }

    /// The people rows of the members whose membership changed in this commit in `rooms`.
    private static func refreshPeople(_ rooms: [RoomId], ownUser: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !rooms.isEmpty else {
            return
        }
        let commit = try txn.query(PendingCommitQuery.next, NoBindings()).first ?? 0
        for roomId in rooms {
            guard case .interned(let room) = try txn.lookup(roomId) else {
                continue
            }
            let changed = try txn.query(ChangedMembersQuery.inCommit, Parameters(room, commit))
            if changed.count > inlineMembers || changed.contains(ownUser.rawValue) {
                try SearchIndexJob.markRoomPeople(room, in: &txn)
                continue
            }
            for stateKey in changed {
                guard let user = try? UserId(stateKey), case .interned(let nid) = try txn.lookup(user) else {
                    continue
                }
                try PeopleDirectory.refresh(nid, in: &txn)
            }
        }
    }
}

/// The rooms one transaction's marks give directory work, each list sorted by room ID so the writes run in a
/// stable order.
private struct DirectoryWork {
    /// Rooms whose summary, membership or state changed: their room rows are refreshed.
    let rooms: [RoomId]
    /// Rooms whose membership changed: their changed members' people rows are refreshed.
    let memberRooms: [RoomId]

    /// The work of `dirty`.
    init(_ dirty: DirtySet) {
        rooms = Self.rooms(of: [.summary, .membership, .roomState], in: dirty)
        memberRooms = Self.rooms(of: [.membership], in: dirty)
    }

    /// Whether the marks name no room of these kinds.
    var isEmpty: Bool { rooms.isEmpty }

    /// The rooms `kinds` mark at room or event scope, sorted.
    private static func rooms(of kinds: [InputKind], in dirty: DirtySet) -> [RoomId] {
        var rooms = Set<RoomId>()
        for kind in kinds {
            for scope in dirty.scopes(of: kind) {
                if case .inside(let room) = scope.room {
                    rooms.insert(room)
                }
            }
        }
        return rooms.sorted { $0.rawValue < $1.rawValue }
    }
}
