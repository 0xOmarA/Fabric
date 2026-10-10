internal import FabricCore
internal import FabricProtocol
package import FabricStore

/// The room-list order projection (DC 10.5, backbone 2.3): one `room_list_entry` row per listed room with
/// its section and `RoomSortKey`.
///
/// Listed are joined, invited and knocked rooms; left and banned rooms, predecessors whose successor the user
/// has joined (one entry per upgrade chain, DC 9.8), invites `InviteVisibility` hides (ignored inviters, blocked
/// invitations) and dismissed invites are not. The section is invites for an invite or knock, else the first of favourites, low priority and server
/// notices the room's tags name, else rooms. It runs at the `crossRoom` stage on `summary`, `unreadCounts`,
/// `membership` and `accountData` and rewrites only the rooms named by dirty scopes, plus the rooms whose entry depends on one of
/// them: every room whose successor chain reaches it within `chainLimit` links (`UpgradeLinks`), since a
/// room's exclusion depends on its successor's membership and on the links that close or break a loop.
/// Finding those reads the tombstone links once per commit, a scan of `room_summary` (one row per room) that
/// returns only tombstoned rooms; the rewrites cost O(k log n) for k affected rooms.
///
/// ```swift
/// let registry = try ProjectionRegistry([RoomSummary(...), RoomListOrder(), ...])
/// ```
package struct RoomListOrder: Projection {
    /// `RoomListOrder`.
    package static let name = ProjectionName("RoomListOrder")
    /// Cross-room.
    package static let stage = ProjectionStage.crossRoom
    /// The inputs of DC 4.2. `accountData` at a room is how a change of the ignore list or of the invite permission
    /// reaches an invite whose summary it leaves unchanged (DC 9.2).
    package static let inputs: Set<InputKind> = [.summary, .unreadCounts, .membership, .accountData]
    /// Room-list order.
    package static let output = InputKind.roomListOrder

    /// The most upgrade links followed when looking for a loop (DC 9.8).
    static let chainLimit = 64

    /// The projection.
    package init() {}

    /// Rewrites the entries of the rooms named by the dirty scopes and of the rooms that depend on them: a
    /// tombstone loop whose links arrive in separate commits must re-evaluate the rooms that are not dirty
    /// too, else every room of the loop stays hidden, and a loop broken at one room must re-evaluate the rest
    /// of the old loop, else a superseded room keeps its entry (DC 9.8).
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        var changed: Set<RoomNid> = []
        for roomId in Self.rooms(in: dirty) {
            if case .interned(let nid) = try txn.lookup(roomId) {
                changed.insert(nid)
            }
        }
        guard !changed.isEmpty else {
            return
        }
        let links = UpgradeLinks(try txn.query(ListUpgradeLinkQuery.all, NoBindings()))
        for room in links.dependents(of: changed, chainLimit: Self.chainLimit).sorted() {
            try update(room, in: &txn)
        }
    }

    /// Rewrites the scope's room entry.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let roomId) = scope.room, case .interned(let nid) = try txn.lookup(roomId) else {
            return
        }
        try update(nid, in: &txn)
    }

    /// The digest of the entry a rebuild would write.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .inside(let roomId) = scope.room, case .interned(let nid) = try snapshot.lookup(roomId) else {
            return Self.digest(nil)
        }
        switch try Self.placement(of: nid, in: snapshot) {
        case .listed(let entry): return Self.digest(entry)
        case .excluded: return Self.digest(nil)
        }
    }

    /// The digest of the stored entry.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .inside(let roomId) = scope.room, case .interned(let nid) = try snapshot.lookup(roomId) else {
            return Self.digest(nil)
        }
        return Self.digest(try snapshot.query(StoredListEntryQuery.ofRoom, nid).first)
    }

    /// Where `room` belongs in the list, from its summary, membership and invite.
    static func placement<Store: SummaryReading & ~Copyable>(of room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> RoomListPlacement
    {
        guard let membership = try ownMembership(of: room, in: store) else {
            return .excluded(.notKnown)
        }
        guard let summary = try store.query(ListSummaryQuery.ofRoom, room).first else {
            return .excluded(.notSummarised)
        }
        switch membership {
        case .left, .banned:
            return .excluded(.notAMember)
        case .invited, .knocked:
            if let exclusion = try inviteExclusion(of: room, in: store) {
                return .excluded(exclusion)
            }
            return listed(room, in: .invites, summary: summary)
        case .joined:
            if try isSuperseded(room, summary: summary, in: store) {
                return .excluded(.upgraded)
            }
            return listed(room, in: section(of: RoomTags(encoded: summary.tags) ?? .untagged), summary: summary)
        }
    }

    /// The entry of `room` in `section`, positioned by its activity key.
    private static func listed(_ room: RoomNid, in section: ListSection, summary: ListSummaryRow) -> RoomListPlacement {
        .listed(ListEntryRow(section: section, key: RoomSortKey(section: section, activity: summary.activity, room: room)))
    }

    /// The first of favourites, low priority and server notices the tags name, else rooms (DC 10.5).
    static func section(of tags: RoomTags) -> ListSection {
        if tags.contains(.favourite) {
            return .favourites
        }
        if tags.contains(.lowPriority) {
            return .lowPriority
        }
        return tags.contains(.serverNotice) ? .serverNotices : .rooms
    }

    /// Writes the room's entry when it changed.
    private func update(_ room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let roomId) = try txn.identifier(of: room) else {
            return
        }
        let stored = try txn.query(StoredListEntryQuery.ofRoom, room).first
        let marks = StatementEffect.changes([.roomListOrder: [.room(roomId)]])
        switch try Self.placement(of: room, in: txn) {
        case .listed(let entry) where entry != stored:
            try txn.execute(ListEntryUpsert.row, Parameters(room, entry.section, entry.key.bytes), effect: marks)
        case .excluded where stored != nil:
            try txn.execute(ListEntryDelete.row, room, effect: marks)
        case .listed, .excluded:
            return
        }
    }

    /// Why an invite is hidden: a dismissal of this very invite, or what `InviteVisibility` says (an ignored inviter,
    /// or invitations blocked by `m.invite_permission_config`), the predicate PN's ledger reads too (DC 9.2).
    private static func inviteExclusion<Store: SummaryReading & ~Copyable>(of room: RoomNid, in store: borrowing Store)
        throws(StoreFailure) -> ListExclusion?
    {
        guard let invite = try store.query(ListInviteQuery.ofRoom, room).first else {
            return nil
        }
        if case .dismissed = invite.dismissal {
            return .dismissedInvite
        }
        switch try InviteVisibility.of(inviter: invite.inviter, in: store) {
        case .shown: return nil
        case .hidden(.ignoredInviter): return .ignoredInviter
        case .hidden(.invitesBlocked): return .invitesBlocked
        }
    }

    /// Whether the room is a predecessor whose successor the user has joined; in an upgrade loop the room
    /// with the highest room ID keeps its entry (DC 9.8).
    private static func isSuperseded<Store: SummaryReading & ~Copyable>(
        _ room: RoomNid, summary: ListSummaryRow, in store: borrowing Store
    ) throws(StoreFailure) -> Bool {
        guard let successor = summary.successor, successor != room, try ownMembership(of: successor, in: store) == .joined else {
            return false
        }
        var chain: [RoomNid] = [room]
        var next: RoomNid? = successor
        while let current = next, chain.count <= chainLimit {
            if current == room {
                return try !isHighest(room, among: chain, in: store)
            }
            guard !chain.contains(current) else {
                return true
            }
            chain.append(current)
            next = try store.query(ListSummaryQuery.ofRoom, current).first?.successor
        }
        return true
    }

    /// Whether `room` has the highest room ID of the rooms of an upgrade loop.
    private static func isHighest<Store: SummaryReading & ~Copyable>(
        _ room: RoomNid, among loop: [RoomNid], in store: borrowing Store
    ) throws(StoreFailure) -> Bool {
        var ids: [RoomNid: RoomId] = [:]
        for nid in loop {
            if case .interned(let id) = try store.identifier(of: nid) {
                ids[nid] = id
            }
        }
        guard let own = ids[room] else {
            return false
        }
        return ids.values.allSatisfy { $0 <= own }
    }

    /// The room's own membership, nil for a room without `room_meta`.
    private static func ownMembership<Store: SummaryReading & ~Copyable>(of room: RoomNid, in store: borrowing Store)
        throws(StoreFailure) -> OwnMembership?
    {
        guard let code = try store.query(ListMembershipQuery.ofRoom, room).first else {
            return nil
        }
        guard let membership = OwnMembership(rawValue: code) else {
            throw .corruptRow(RowLocation(module: .sync, column: "room_meta.own_membership", defect: .unknownCode(code)))
        }
        return membership
    }

    /// The rooms named by scopes of the inputs, in room-ID order.
    private static func rooms(in dirty: DirtySet) -> [RoomId] {
        let rooms = inputs.flatMap { dirty.scopes(of: $0) }.compactMap { scope -> RoomId? in
            switch scope.room {
            case .inside(let room): room
            case .outsideRooms: nil
            }
        }
        return Set(rooms).sorted()
    }

    /// The digest of one entry, or of its absence.
    private static func digest(_ entry: ListEntryRow?) -> ProjectionDigest {
        var digester = ProjectionDigester()
        if let entry {
            digester.add(entry.section.rawValue)
            digester.add(entry.key.bytes)
        } else {
            digester.add(0)
        }
        return digester.finish()
    }
}

/// Where a room belongs in the list.
enum RoomListPlacement: Sendable, Equatable {
    /// Listed with this entry.
    case listed(ListEntryRow)
    /// Not listed, for this reason.
    case excluded(ListExclusion)
}

/// Why a room has no list entry (DC 10.5).
enum ListExclusion: Sendable, Equatable {
    /// The store has no `room_meta` row.
    case notKnown
    /// The summary has not been computed.
    case notSummarised
    /// Left or banned.
    case notAMember
    /// Superseded by a joined successor.
    case upgraded
    /// An invite from an ignored user.
    case ignoredInviter
    /// An invite the user dismissed.
    case dismissedInvite
    /// An invite while the user's `m.invite_permission_config` blocks invitations.
    case invitesBlocked
}
