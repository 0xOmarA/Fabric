internal import FabricCore
internal import FabricProtocol
package import FabricStore

/// The room-list order projection (DC 10.5, backbone 2.3): one `room_list_entry` row per listed room with
/// its section and `RoomSortKey`, and one `room_user_tag` row per listed room and user tag with its `TagOrderKey`.
///
/// Listed are joined, invited and knocked rooms and the rooms held after a removal or a ban (`HeldRooms`); other
/// left and banned rooms, predecessors whose successor the user has joined (one entry per upgrade chain, DC 9.8),
/// invites `InviteVisibility` hides (ignored inviters, blocked invitations) and dismissed invites are not. The
/// section is invites for an invite or knock, else the first of favourites, low priority and server notices the
/// room's tags name, else rooms; inside favourites, low priority and server notices the rooms follow the `order` of
/// the tag that chose the section (`tags.md`), then activity. Each user tag the room carries (`TagMeaning.user`)
/// indexes the room under that tag by the tag's own `order`, then activity, so the per-tag query reads the rooms of
/// one tag in that tag's order. An `m.tag` change of an `order` alone changes the room's summary tags, so the
/// room's entry and tag rows are rewritten in the same commit. It runs at the `crossRoom` stage on `summary`, `unreadCounts`,
/// `membership` and `accountData` and rewrites only the rooms named by dirty scopes, plus the rooms whose entry depends on one of
/// them: every room whose successor chain reaches it within `chainLimit` links (`UpgradeLinks`), since a
/// room's exclusion depends on its successor's membership and on the links that close or break a loop.
/// Finding those seeks the predecessors of each changed room and of each predecessor found
/// (`room_summary_successor`), so neither the walk nor the rewrites read a row per stored room; the rewrites cost
/// O(k log n) for k affected rooms (Law 11).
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
        for room in try UpgradeLinks.dependents(of: changed, chainLimit: Self.chainLimit, in: txn).sorted() {
            try Self.update(room, in: &txn)
        }
    }

    /// Rewrites the scope's room entry.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let roomId) = scope.room, case .interned(let nid) = try txn.lookup(roomId) else {
            return
        }
        try Self.update(nid, in: &txn)
    }

    /// The digest of the entry a rebuild would write.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .inside(let roomId) = scope.room, case .interned(let nid) = try snapshot.lookup(roomId) else {
            return Self.digest(nil, tags: [])
        }
        switch try Self.placement(of: nid, id: roomId, in: snapshot) {
        case .listed(let listed): return Self.digest(listed.entry, tags: listed.userTags)
        case .excluded: return Self.digest(nil, tags: [])
        }
    }

    /// The digest of the stored entry and user-tag rows.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .inside(let roomId) = scope.room, case .interned(let nid) = try snapshot.lookup(roomId) else {
            return Self.digest(nil, tags: [])
        }
        return Self.digest(try snapshot.query(StoredListEntryQuery.ofRoom, nid).first, tags: try snapshot.query(StoredUserTagsQuery.ofRoom, nid))
    }

    /// Writes `room`'s entry and user-tag rows again from its summary, membership, hold and invite: the rewrite
    /// `RoomListRekeyJob` asks for after a migration changed the stored layout.
    package static func rewrite(_ room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try update(room, in: &txn)
    }

    /// Where `room` belongs in the list, from its summary, membership and invite.
    static func placement<Store: SummaryReading & ~Copyable>(of room: RoomNid, id: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> RoomListPlacement
    {
        guard let membership = try ownMembership(of: room, in: store) else {
            return .excluded(.notKnown)
        }
        guard let summary = try store.query(ListSummaryQuery.ofRoom, room).first else {
            return .excluded(.notSummarised)
        }
        switch membership {
        case .outsider:
            return .excluded(.notAMember)
        case .left, .banned:
            guard case .held = try HeldRooms.hold(of: room, in: store) else {
                return .excluded(.notAMember)
            }
            if try isSuperseded(room, summary: summary, in: store) {
                return .excluded(.upgraded)
            }
            return listed(room, id: id, by: RoomTags(encoded: summary.tags) ?? .untagged, summary: summary, held: true)
        case .invited, .knocked:
            if let exclusion = try inviteExclusion(of: room, in: store) {
                return .excluded(exclusion)
            }
            return .listed(
                ListedRoom(
                    entry: ListEntryRow(
                        section: .invites,
                        key: RoomSortKey(section: .invites, position: TagOrderKey(order: .unordered, activity: summary.activity, room: room))),
                    userTags: []))
        case .joined:
            if try isSuperseded(room, summary: summary, in: store) {
                return .excluded(.upgraded)
            }
            return listed(room, id: id, by: RoomTags(encoded: summary.tags) ?? .untagged, summary: summary, held: false)
        }
    }

    /// The entry of a joined or held `room` in the section its `tags` choose, positioned by the choosing tag's order
    /// and its activity, with its user-tag rows.
    private static func listed(_ room: RoomNid, id: RoomId, by tags: RoomTags, summary: ListSummaryRow, held: Bool) -> RoomListPlacement {
        let choice = section(of: tags)
        let key = RoomSortKey(section: choice.section, position: TagOrderKey(order: choice.order, activity: summary.activity, room: room))
        let alphabetical = held || choice.section == .rooms || choice.section == .serverNotices
        let sidebarOrder = alphabetical ? [UInt8(ListSection.rooms.rawValue)] + summary.sidebarNameKey + Array(id.rawValue.utf8) : key.bytes
        return .listed(
            ListedRoom(entry: ListEntryRow(section: choice.section, key: key, sidebarOrder: sidebarOrder),
                       userTags: userTags(of: tags, summary: summary, room: room)))
    }

    /// The first of favourites, low priority and server notices the tags name, with that tag's `order`, else rooms
    /// without an order (DC 10.5).
    static func section(of tags: RoomTags) -> SectionChoice {
        if let entry = tags.entries.first(where: { $0.name == .favourite }) {
            return SectionChoice(section: .favourites, order: TagSortOrder(text: entry.order))
        }
        if let entry = tags.entries.first(where: { $0.name == .lowPriority }) {
            return SectionChoice(section: .lowPriority, order: TagSortOrder(text: entry.order))
        }
        if let entry = tags.entries.first(where: { $0.name == .serverNotice }) {
            return SectionChoice(section: .serverNotices, order: TagSortOrder(text: entry.order))
        }
        return SectionChoice(section: .rooms, order: .unordered)
    }

    /// The user-tag rows of a listed room: one per distinct user tag (`TagMeaning.user`), keyed by that tag's order
    /// and the room's activity, in the byte order of the names (`StoredUserTagsQuery`'s order). Names are told apart
    /// by their bytes, not by Swift's canonical equivalence, since `m.tag` keys a precomposed and a decomposed accent
    /// as two tags.
    private static func userTags(of tags: RoomTags, summary: ListSummaryRow, room: RoomNid) -> [UserTagRow] {
        var rows: [[UInt8]: UserTagRow] = [:]
        for entry in tags.entries {
            guard case .user(let tag) = entry.name.meaning else {
                continue
            }
            let name = tag.name.wireValue
            let bytes = Array(name.utf8)
            guard rows[bytes] == nil else {
                continue
            }
            rows[bytes] = UserTagRow(name: name, key: TagOrderKey(order: TagSortOrder(text: entry.order), activity: summary.activity, room: room))
        }
        return rows.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.value)
    }

    /// Writes the room's entry and user-tag rows where they changed.
    private static func update(_ room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let roomId) = try txn.identifier(of: room) else {
            return
        }
        let stored = try txn.query(StoredListEntryQuery.ofRoom, room).first
        let storedTags = try txn.query(StoredUserTagsQuery.ofRoom, room)
        let marks = StatementEffect.changes([.roomListOrder: [.room(roomId)]])
        let wantedTags: [UserTagRow]
        switch try placement(of: room, id: roomId, in: txn) {
        case .listed(let listed):
            wantedTags = listed.userTags
            if listed.entry != stored {
                try txn.execute(ListEntryUpsert.row, Parameters(room, listed.entry.section, listed.entry.key.bytes, listed.entry.sidebarOrder), effect: marks)
            }
        case .excluded:
            wantedTags = []
            if stored != nil {
                try txn.execute(ListEntryDelete.row, room, effect: marks)
            }
        }
        guard wantedTags != storedTags else {
            return
        }
        try txn.execute(UserTagDelete.ofRoom, room, effect: marks)
        for tag in wantedTags {
            try txn.execute(UserTagInsert.row, Parameters(tag.name, room, tag.key.bytes), effect: marks)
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

    /// The digest of one entry, or of its absence, and of the room's user-tag rows.
    private static func digest(_ entry: ListEntryRow?, tags: [UserTagRow]) -> ProjectionDigest {
        var digester = ProjectionDigester()
        if let entry {
            digester.add(entry.section.rawValue)
            digester.add(entry.key.bytes)
            digester.add(entry.sidebarOrder)
        } else {
            digester.add(0)
        }
        for tag in tags {
            digester.add(tag.name)
            digester.add(tag.key.bytes)
        }
        return digester.finish()
    }
}

/// Where a room belongs in the list.
enum RoomListPlacement: Sendable, Equatable {
    /// Listed with this entry and these user-tag rows.
    case listed(ListedRoom)
    /// Not listed, for this reason.
    case excluded(ListExclusion)
}

/// A listed room's rows: its entry and, for each user tag it carries, its position under that tag.
struct ListedRoom: Sendable, Equatable {
    /// The `room_list_entry` row.
    let entry: ListEntryRow
    /// The `room_user_tag` rows, in name order.
    let userTags: [UserTagRow]
}

/// The section a room's tags choose and the `order` of the tag that chose it.
struct SectionChoice: Sendable, Equatable {
    /// The section.
    let section: ListSection
    /// The choosing tag's order; `unordered` for rooms.
    let order: TagSortOrder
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
