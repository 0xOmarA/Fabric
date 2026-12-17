package import FabricCore
internal import FabricNotify
package import FabricPresentation
package import FabricStore
package import FabricSync
package import Foundation

/// The spaces rail's live query (ES 1.8.2, DC 9.6): the joined top-level spaces in room-list order (spaces that are
/// not a displayed child of another joined space), each with its title, avatar and mark (DESIGN.md 3.5.3), read in one
/// snapshot.
///
/// It listens to summaries, the space graph, the list order, the unread counts and the push rules, so a new space, a
/// renamed one, a space moved under another or a room of a space turning unread reaches the rail at the next frame;
/// each read runs one query for the spaces, one for the unread rooms inside all of them and one for the push rules,
/// never one per space.
nonisolated package struct SpacesRailDefinition: LiveQueryDefinition {
    /// The most spaces the rail shows.
    package static let limit = 200
    /// The account whose push rules decide which rooms have their alerts hidden (they raise no mark); nil reads every
    /// room's alerts as shown.
    private let account: UserId?
    private let pushRules = StoredPushRules()

    package init(account: UserId? = nil) {
        self.account = account
    }

    /// The projections a rail item is made of.
    package var interest: Set<InputKind> {
        [.summary, .spaceGraph, .roomListOrder, .unreadCounts, .pushRules]
    }

    /// Any change of those projections concerns the rail.
    package func touches(_ changes: DirtySet, parameters: SpacesRailParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The top-level spaces with their summaries and marks: one read of the spaces, one of the unread rooms inside all
    /// of them and, when any is unread, one of the push rules, however many spaces there are.
    package func read(_ parameters: SpacesRailParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [SpaceRailEntry] {
        var entries = try snapshot.query(topLevelSpacesQuery, Int64(Self.limit))
        guard !entries.isEmpty else { return [] }
        let marks = try self.marks(of: Set(entries.map(\.nid)), in: snapshot)
        for index in entries.indices {
            entries[index].mark = marks[entries[index].nid] ?? .none
        }
        return entries
    }

    /// Each of `spaces`' mark (3.5.3): the number of its rooms with a highlight, else a dot while one of its rooms is
    /// unread with alerts on (a notification count, a highlight or marked unread); rooms with alerts hidden raise
    /// neither. The rooms of every space are read in one query and the push rules once, for all of them.
    private func marks(of spaces: Set<Int64>, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [Int64: SpaceTileMark] {
        let unread = try snapshot.query(spaceUnreadRoomsQuery, SpaceNidSet(spaces))
        guard !unread.isEmpty else {
            return [:]
        }
        let hidden: Set<RoomId> =
            if let account {
                try NotificationRulesReading.roomsWithAlertsHidden(Array(Set(unread.map(\.room))), account: account, in: snapshot, decoder: pushRules)
            } else {
                []
            }
        let bySpace = Dictionary(grouping: unread.filter { !hidden.contains($0.room) }, by: \.space)
        return bySpace.mapValues { shown in SpaceTileMark(mentionedRooms: shown.count { $0.highlight > 0 }, unreadRooms: shown.count) }
    }

    /// The rail's items and their diff from what the rail shows.
    package func build(_ page: [SpaceRailEntry], parameters: SpacesRailParameters, prior: Prior<SpacesRailOutput>) -> SpacesRailOutput {
        let items = page.map { entry in
            SpaceRailItem(id: entry.space, title: RoomTitle(entry.name, locale: parameters.locale), avatar: entry.avatar, mark: entry.mark)
        }
        let diff: ListDiff =
            switch prior {
            case .nothingShown: .inserting(count: items.count)
            case .shown(let shown): ListDiffer.diff(from: shown.items, to: items)
            }
        return SpacesRailOutput(items: items, diff: diff)
    }
}

/// What the rail asks for: the locale titles are formatted in.
nonisolated package struct SpacesRailParameters: Sendable, Equatable {
    /// The locale.
    package let locale: Locale

    /// Parameters for `locale`.
    package init(locale: Locale) {
        self.locale = locale
    }
}

/// One space as read.
nonisolated package struct SpaceRailEntry: Sendable, SQLRowDecodable {
    package let space: RoomId
    fileprivate let nid: Int64
    fileprivate let name: RoomDisplayName
    fileprivate let avatar: MxcUri?
    package fileprivate(set) var mark = SpaceTileMark.none

    package init(row: borrowing RowCursor) throws(StoreFailure) {
        let id = try row.text(0)
        do {
            space = try RoomId(id)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        nid = try row.int64(1)
        name = try EncodedRoomDisplayName(bytes: row.blob(2)).decoded()
        avatar = try row.optionalText(3).map { text throws(StoreFailure) in
            guard let uri = try? MxcUri(text) else { throw row.failure(3, .outOfRange) }
            return uri
        }
    }
}

nonisolated package enum SpaceTileMark: Sendable, Hashable {
    /// Nothing unread.
    case none
    /// A room of the space is unread with alerts on.
    case dot
    /// This many rooms of the space carry a highlight.
    case mentions(Int)

    /// The mark of a space with `mentionedRooms` rooms carrying a highlight among `unreadRooms` unread with alerts on.
    package init(mentionedRooms: Int, unreadRooms: Int) {
        if mentionedRooms > 0 {
            self = .mentions(mentionedRooms)
        } else if unreadRooms > 0 {
            self = .dot
        } else {
            self = .none
        }
    }
}

/// One space as the rail shows it.
nonisolated package struct SpaceRailItem: Sendable, Identifiable, Equatable {
    package let id: RoomId
    package let title: RoomTitle
    /// Its photo, if it has one.
    package let avatar: MxcUri?
    package let mark: SpaceTileMark

    /// The space `id` titled `title`, with its photo `avatar` and its mark.
    package init(id: RoomId, title: RoomTitle, avatar: MxcUri? = nil, mark: SpaceTileMark = .none) {
        self.id = id
        self.title = title
        self.avatar = avatar
        self.mark = mark
    }
}

/// What the rail's builder produces.
nonisolated package struct SpacesRailOutput: Sendable {
    /// The spaces, in list order.
    package let items: [SpaceRailItem]
    /// The change from the spaces shown before.
    package let diff: ListDiff
}

/// One unread room inside a space: the space's room integer, the room's ID and its highlight count.
nonisolated struct SpaceUnreadRoomRow: Sendable, SQLRowDecodable {
    /// The space whose closure holds the room.
    let space: Int64
    let room: RoomId
    let highlight: Int64

    /// Decodes the row; a room ID that no longer validates is a corrupt row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        space = try row.int64(0)
        let text = try row.text(1)
        do {
            room = try RoomId(text)
        } catch {
            throw row.failure(1, .outOfRange)
        }
        highlight = try row.int64(2)
    }
}

/// The listed rooms inside the rail's top-level spaces (each space's closure, subspaces' rooms included), each with its
/// space, that are unread with alerts on before the push rules are applied: a notification count, a highlight or
/// marked unread, as the Unread filter counts them. One read serves every tile: it seeks each top-level space's
/// closure on its primary key (`space_nid` first) and probes each room's main unread row, so it reads the rooms of at
/// most the rail's 200 spaces, never the closures of their subspaces nor a scan of `space_closure`, which has no
/// index on `room_nid`. `CROSS JOIN` keeps the spaces as the outer loop.
/// The rail reads it at frames that concern it.
/// Binds the top-level spaces' room integers.
nonisolated private let spaceUnreadRoomsQuery: some StoreQuery<SpaceNidSet, SpaceUnreadRoomRow> = SyncModule.query(
    """
    SELECT c.space_nid, r.room_id, u.highlight
    FROM json_each(?1) AS n
    CROSS JOIN space_closure AS c ON c.space_nid = n.value
    JOIN room_unread AS u ON u.room_nid = c.room_nid AND u.thread = 1 AND u.root_nid = -1
    JOIN room_list_entry AS e ON e.room_nid = c.room_nid
    JOIN room_ref AS r ON r.room_nid = c.room_nid
    WHERE c.room_nid <> c.space_nid AND (u.notify > 0 OR u.highlight > 0 OR u.marked_unread = 2)
    """
)

/// A set of space room integers bound as one JSON array of numbers, which `json_each` reads back.
nonisolated struct SpaceNidSet: SQLBindable {
    /// The integers, in ascending order so the same set binds the same text.
    let nids: [Int64]

    /// The bindings of `nids`.
    init(_ nids: Set<Int64>) {
        self.nids = nids.sorted()
    }

    /// Binds the JSON text.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try "[\(nids.map(String.init).joined(separator: ","))]".bind(to: &cursor)
    }
}

/// The joined top-level spaces in list order: listed rooms whose summary kind is a space and that no other space's
/// closure contains.
/// The rail reads it at frames that concern it.
/// Binds the limit.
nonisolated private let topLevelSpacesQuery: some StoreQuery<Int64, SpaceRailEntry> = SyncModule.query(
    """
    SELECT r.room_id, e.room_nid, s.display_name, s.avatar_mxc
    FROM room_list_entry AS e
    JOIN room_summary AS s ON s.room_nid = e.room_nid
    JOIN room_meta AS m ON m.room_nid = e.room_nid AND m.own_membership = 1
    JOIN room_ref AS r ON r.room_nid = e.room_nid
    WHERE s.kind = 2
      AND NOT EXISTS (SELECT 1 FROM space_closure AS c WHERE c.room_nid = e.room_nid AND c.space_nid <> e.room_nid)
    ORDER BY e.sort_key
    LIMIT ?1
    """
)
