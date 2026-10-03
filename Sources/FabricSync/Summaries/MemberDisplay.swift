internal import FabricCore
internal import FabricStore

/// Disambiguated member names (`member_display`, DC 3.5, 9.3, rooms M13), written by the summary projection
/// for every member row and recomputed only for names that may collide with a changed member.
///
/// The name of a member follows the spec ("Calculating the display name for a user"): the raw user ID when
/// the member event has no usable `displayname`, the display name when no other joined or invited member uses
/// it, and otherwise `name (user id)`. A change can only alter the names of members who share the changed
/// member's old or new display name, so `update` recomputes those names alone, reading the room's member
/// index once per affected name inside SQLite and holding only the matching rows in memory; past
/// `fullRecomputeThreshold` affected names it recomputes the room in one pass.
enum MemberDisplay {
    /// Affected names beyond which one pass over the room's members is cheaper than a lookup per name.
    static let fullRecomputeThreshold = 32

    /// The names of `members`, by member.
    static func names(of members: [MemberNameInput]) -> [UserNid: String] {
        let present = members.filter(\.isPresent)
        let counts = Dictionary(grouping: present.compactMap(\.displayName), by: { $0 }).mapValues(\.count)
        return Dictionary(
            uniqueKeysWithValues: members.map { member in
                (member.user, name(of: member, sharedBy: member.displayName.flatMap { counts[$0] } ?? 0))
            })
    }

    /// Brings the room's names up to date after a commit that changed its state; `commit` is the pending
    /// commit, whose member rows are the changed ones.
    static func update(room: RoomNid, commit: CommitSeq, scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let changed = try txn.query(ChangedMemberQuery.inCommit, Parameters(room, commit))
        let orphans = try txn.query(MemberDisplayOrphanQuery.ofRoom, room)
        guard !changed.isEmpty || !orphans.isEmpty else {
            return
        }
        var affected = Set(changed.compactMap(\.displayName))
        for member in changed {
            if let old = try txn.query(MemberDisplayQuery.name, Parameters(room, member.user)).first {
                affected.insert(baseName(of: old, user: member.id))
            }
        }
        for orphan in orphans {
            affected.insert(baseName(of: orphan.name, user: orphan.id))
        }
        let members = try members(sharing: affected, with: changed, room: room, in: txn)
        try write(names(of: members), room: room, scopes: scopes, in: &txn)
        for orphan in orphans {
            try txn.execute(MemberDisplayDelete.one, Parameters(room, orphan.user), effect: .changes([.summary: scopes]))
        }
    }

    /// The changed members and every member whose display name is one of `names`: complete for each of those
    /// names, so their uniqueness counts are exact. Past `fullRecomputeThreshold` names, every member.
    private static func members(
        sharing names: Set<String>, with changed: [MemberNameInput], room: RoomNid, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> [MemberNameInput] {
        guard names.count <= fullRecomputeThreshold else {
            return try txn.query(MemberNameInputQuery.ofRoom, MemberNameBindings(room))
        }
        var collected = Dictionary(uniqueKeysWithValues: changed.map { ($0.user, $0) })
        for name in names.sorted() {
            for member in try txn.query(MemberNameInputQuery.named, MemberNameBindings(room, name)) {
                collected[member.user] = member
            }
        }
        return collected.values.sorted { $0.user < $1.user }
    }

    /// Rewrites every name of the room from its member index (rebuild).
    static func rebuild(room: RoomNid, scopes: Set<DirtyScope>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(MemberDisplayClear.room, room, effect: .changes([.summary: scopes]))
        try write(names(of: try txn.query(MemberNameInputQuery.ofRoom, MemberNameBindings(room))), room: room, scopes: scopes, in: &txn)
    }

    /// The names a rebuild would write, from primary data.
    static func computed<Store: SummaryReading & ~Copyable>(room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> [UserNid: String]
    {
        names(of: try store.query(MemberNameInputQuery.ofRoom, MemberNameBindings(room)))
    }

    /// The stored names of the room.
    static func stored<Store: SummaryReading & ~Copyable>(room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> [UserNid: String]
    {
        Dictionary(
            try store.query(MemberDisplayRowQuery.ofRoom, room).map { ($0.user, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// Writes the names that differ from the stored ones.
    private static func write(_ names: [UserNid: String], room: RoomNid, scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for (user, name) in names.sorted(by: { $0.key < $1.key }) {
            let stored = try txn.query(MemberDisplayQuery.name, Parameters(room, user)).first
            guard stored != name else {
                continue
            }
            try txn.execute(MemberDisplayWrite.upsert, Parameters(room, user, name), effect: .changes([.summary: scopes]))
        }
    }

    /// The name of `member` when `sharedBy` present members (itself included) use its display name.
    private static func name(of member: MemberNameInput, sharedBy count: Int) -> String {
        guard let displayName = member.displayName else {
            return member.id.rawValue
        }
        let others = member.isPresent ? count - 1 : count
        return others > 0 ? disambiguated(displayName, user: member.id) : displayName
    }

    /// `name (user id)`.
    private static func disambiguated(_ name: String, user: UserId) -> String {
        "\(name) (\(user.rawValue))"
    }

    /// The display name a stored name was computed from: the stored name without a disambiguating suffix.
    private static func baseName(of stored: String, user: UserId) -> String {
        let suffix = " (\(user.rawValue))"
        return stored.hasSuffix(suffix) ? String(stored.dropLast(suffix.count)) : stored
    }
}

/// One member as name disambiguation reads it.
struct MemberNameInput: Sendable, Equatable {
    /// The member's integer.
    let user: UserNid
    /// The member's ID.
    let id: UserId
    /// The `displayname` of the member event, when present and not blank.
    let displayName: String?
    /// The membership the member event states.
    let membership: Membership

    /// Whether the member counts for uniqueness: joined or invited (spec).
    var isPresent: Bool {
        switch membership {
        case .join, .invite: true
        case .knock, .leave, .ban, .unknown: false
        }
    }
}

/// One stored name with its member's ID.
struct MemberDisplayRow: Sendable, Equatable {
    /// The member's integer.
    let user: UserNid
    /// The member's ID.
    let id: UserId
    /// The stored name.
    let name: String
}
