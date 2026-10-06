internal import FabricCore
internal import FabricStore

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
enum DirectoryMaintenance {
    /// Changed members refreshed inline per room.
    static let inlineMembers = 200

    /// The directory work of one transaction's marks.
    static func apply(_ dirty: DirtySet, ownUser: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let roomKinds: [InputKind] = [.summary, .membership, .roomState]
        var rooms = Set<RoomId>()
        for kind in roomKinds {
            for scope in dirty.scopes(of: kind) {
                if case .inside(let room) = scope.room {
                    rooms.insert(room)
                }
            }
        }
        for roomId in rooms.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard case .interned(let room) = try txn.lookup(roomId) else {
                continue
            }
            try RoomDirectory.refresh(room, in: &txn)
        }
        try refreshPeople(dirty, ownUser: ownUser, in: &txn)
    }

    /// The room row of `room` (rebuild).
    static func refreshRoom(_ room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try RoomDirectory.refresh(room, in: &txn)
    }

    /// The people rows of the members whose membership changed in this commit.
    private static func refreshPeople(_ dirty: DirtySet, ownUser: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        var rooms = Set<RoomId>()
        for scope in dirty.scopes(of: .membership) {
            if case .inside(let room) = scope.room {
                rooms.insert(room)
            }
        }
        guard !rooms.isEmpty else {
            return
        }
        let commit = try txn.query(PendingCommitQuery.next, NoBindings()).first ?? 0
        for roomId in rooms.sorted(by: { $0.rawValue < $1.rawValue }) {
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
