internal import FabricCore
internal import FabricStore

/// Disambiguated member names (`member_display`, DC 3.5, 9.3, rooms M13), written by the summary projection
/// for every member row and recomputed only for names that may collide with a changed member.
///
/// The name of a member follows the spec ("Calculating the display name for a user"): the raw user ID when
/// the member event has no usable `displayname`, the display name when no other joined or invited member has one
/// that looks like it, and otherwise `name (user id)`. A name is drawn as `DisplayNames.visible` gives it (nothing
/// invisible or directional in it), and two names collide when their `DisplayNames.key`s are equal (hostile-input A8:
/// "Alice", "Alice\u{200B}" and a Cyrillic "Аlice" each show their user ID), which is stricter than the specification's
/// exact comparison, as it allows. The key is stored as `room_member.name_fold` and compared byte for byte, as SQLite
/// compares it, so the incremental path, the chunked rebuild and the audit's recomputation agree.
///
/// A change can only alter the names of members who share the changed member's old or new key, so
/// `update` costs what the commit changed (Law 11): one read of the commit's member keys
/// (`room_state_by_commit`) with their stored names, one read of the members sharing an affected key
/// (`room_member_by_fold`) with theirs, and a write per name that differs. It never reads the whole room.
/// `rebuildChunk` rewrites a room's names in bounded batches for a repair (DC 6.9).
///
/// ```swift
/// try MemberDisplay.update(room: nid, commit: commit, scopes: [.room(id)], in: &txn)
/// ```
enum MemberDisplay {
    /// Members read per batch of a chunked rebuild, between two checks of its budget (it divides
    /// `RoomRebuildBudget.standard`).
    static let rebuildBatch: Int64 = 250

    /// The names of `members`, by member.
    static func names(of members: [MemberNameInput]) -> [UserNid: String] {
        let present = members.filter(\.isPresent)
        let counts = Dictionary(grouping: present.compactMap(\.displayName).compactMap(MemberNameKey.of), by: { $0 }).mapValues(\.count)
        return Dictionary(
            uniqueKeysWithValues: members.map { member in
                (member.user, name(of: member, sharedBy: member.displayName.flatMap(MemberNameKey.of).flatMap { counts[$0] } ?? 0))
            })
    }

    /// Brings the room's names up to date after a commit that changed its state; `commit` is the pending
    /// commit, whose member keys are the changed ones.
    static func update(room: RoomNid, commit: CommitSeq, scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let changed = try txn.query(ChangedMemberQuery.inCommit, Parameters(room, commit))
        guard !changed.isEmpty else {
            return
        }
        let affected = Set(
            changed.flatMap { member in
                [member.current?.displayName, member.stored.map { baseName(of: $0, user: member.id) }].compactMap { $0 }
            }.compactMap(MemberNameKey.of))
        let sharing = affected.isEmpty ? [] : try txn.query(MemberNameInputQuery.named, Parameters(room, DisplayNameSet(affected)))
        let present = changed.compactMap { member in member.current.map { MemberNameState(input: $0, stored: member.stored) } }
        let members = Dictionary((present + sharing).map { ($0.input.user, $0) }, uniquingKeysWith: { first, _ in first })
        let computed = names(of: members.values.map(\.input))
        for (user, name) in computed.sorted(by: { $0.key < $1.key }) where members[user]?.stored != name {
            try txn.execute(MemberDisplayWrite.upsert, Parameters(room, user, name), effect: .changes([.summary: scopes]))
        }
        for removed in changed where removed.current == nil && removed.stored != nil {
            try txn.execute(MemberDisplayDelete.one, Parameters(room, removed.user), effect: .changes([.summary: scopes]))
        }
    }

    /// Rewrites every name of the room from its member index in one pass (a whole-room rebuild).
    static func rebuild(room: RoomNid, scopes: Set<DirtyScope>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(MemberDisplayClear.room, room, effect: .changes([.summary: scopes]))
        let computed = names(of: try txn.query(RoomMemberNamesQuery.ofRoom, room))
        for (user, name) in computed.sorted(by: { $0.key < $1.key }) {
            try txn.execute(MemberDisplayWrite.upsert, Parameters(room, user, name), effect: .changes([.summary: scopes]))
        }
    }

    /// Rewrites the names of the room's members after `cursor` (from the first member when `nil`), a batch at a
    /// time in user order, until the batches walked `budget.keys` members or every member is written; each batch
    /// also deletes the stored names of its span of users whose member row is gone. Returns the last user written
    /// while members remain.
    static func rebuildChunk(
        room: RoomNid, after cursor: UserNid?, within budget: RoomRebuildBudget, scopes: Set<DirtyScope>, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> MemberNamesProgress {
        try rebuildChunk(room: room, after: cursor, within: budget, walked: 0, scopes: scopes, in: &txn)
    }

    /// The chunk's batches after `walked` members were walked in it.
    private static func rebuildChunk(
        room: RoomNid, after cursor: UserNid?, within budget: RoomRebuildBudget, walked: Int, scopes: Set<DirtyScope>,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> MemberNamesProgress {
        let bindings = MemberBatchBindings(room: room, after: cursor, limit: rebuildBatch)
        let batch = try txn.query(bindings.query, bindings)
        for member in batch {
            let name = name(of: member.state.input, sharedBy: member.sharing)
            if member.state.stored != name {
                try txn.execute(
                    MemberDisplayWrite.upsert, Parameters(room, member.state.input.user, name), effect: .changes([.summary: scopes]))
            }
        }
        let last = batch.count < rebuildBatch ? nil : batch.last?.state.input.user
        let span = UserSpan(after: cursor, through: last)
        try txn.execute(span.orphanDelete, Parameters(room, span), effect: .changes([.summary: scopes]))
        let total = walked + batch.count
        switch (last, budget.isSpent(after: total)) {
        case (.none, _): return .finished
        case (.some(let last), true): return .more(after: last)
        case (.some(let last), false): return try rebuildChunk(room: room, after: last, within: budget, walked: total, scopes: scopes, in: &txn)
        }
    }

    /// The names a rebuild would write, from primary data.
    static func computed<Store: SummaryReading & ~Copyable>(room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> [UserNid: String]
    {
        names(of: try store.query(RoomMemberNamesQuery.ofRoom, room))
    }

    /// The stored names of the room.
    static func stored<Store: SummaryReading & ~Copyable>(room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> [UserNid: String]
    {
        Dictionary(
            try store.query(MemberDisplayRowQuery.ofRoom, room).map { ($0.user, $0.name) }, uniquingKeysWith: { first, _ in first })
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

/// Where a chunked rebuild of a room's member names stands after a chunk.
enum MemberNamesProgress: Sendable, Equatable {
    /// Members after this user remain.
    case more(after: UserNid)
    /// Every member's name is written and no stored name is left without a member.
    case finished
}

/// The look-alike key of a member's display name as `room_member.name_fold` stores it: `DisplayNames.key` of the name,
/// none for a name with nothing visible in it.
enum MemberNameKey {
    /// The key of `displayName` (the stored or the visible name: the key removes what is invisible itself).
    static func of(_ displayName: String) -> ExactName? {
        let key = DisplayNames.key(displayName)
        return key.isEmpty ? nil : ExactName(key)
    }
}

/// A text compared by its exact UTF-8 bytes, as SQLite's `BINARY` collation compares it (Swift's `String` equality
/// would merge canonically equivalent spellings that SQLite keeps apart).
struct ExactName: Sendable, Hashable {
    /// The bytes.
    private let bytes: [UInt8]

    /// The exact form of `text`.
    init(_ text: String) {
        bytes = Array(text.utf8)
    }

    /// The text, byte for byte.
    var text: String {
        String(decoding: bytes, as: UTF8.self)
    }
}

/// One member as name disambiguation reads it.
struct MemberNameInput: Sendable, Equatable {
    /// The member's integer.
    let user: UserNid
    /// The member's ID.
    let id: UserId
    /// The `displayname` of the member event as drawn (`DisplayNames.visible`), when present and not blank.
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

/// One member with the name stored for it, when there is one.
struct MemberNameState: Sendable, Equatable {
    /// The member.
    let input: MemberNameInput
    /// Its row of `member_display`.
    let stored: String?
}

/// One member of a rebuild batch with the number of present members (itself included when present) whose
/// display name's key is its own.
struct MemberNameCount: Sendable, Equatable {
    /// The member and its stored name.
    let state: MemberNameState
    /// The present members using its display name.
    let sharing: Int
}

/// A member whose member key the running commit wrote.
struct ChangedMember: Sendable, Equatable {
    /// The member's integer.
    let user: UserNid
    /// The member's ID.
    let id: UserId
    /// Its index row now; `nil` once the member event reads as absent.
    let current: MemberNameInput?
    /// Its stored name before this update.
    let stored: String?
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
