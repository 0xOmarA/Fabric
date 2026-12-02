package import FabricCore
internal import FabricProtocol
package import FabricStore
package import FabricSync

/// A dynamically resolved scope keeps its identity when a conversation is renamed or a section changes.
package enum ActivityScope: Sendable, Hashable {
    /// A single conversation, whether listed under Rooms or DMs.
    case conversation(RoomId)
    /// The joined descendants of a space.
    case space(RoomId)
    /// One of the Home sidebar's built-in sections.
    case section(ListSection)
    /// A user-created section, identified by its wire tag name.
    case tag(String)
    /// A newer saved scope this build cannot resolve, retained without matching anything.
    case unavailable(String)

    /// The private saved definition and the native check control use the same stable identifier.
    package var storedID: String {
        switch self {
        case .conversation(let room): "room/\(room.rawValue)"
        case .space(let room): "space/\(room.rawValue)"
        case .section(let section): "section/\(section.rawValue)"
        case .tag(let tag): "tag/\(tag)"
        case .unavailable(let id): id
        }
    }

    /// Uses the whole value after the kind. A room or tag name can itself contain a slash.
    package init(storedID: String) {
        guard let delimiter = storedID.firstIndex(of: "/") else { self = .unavailable(storedID); return }
        let value = String(storedID[storedID.index(after: delimiter)...])
        switch storedID[..<delimiter] {
        case "room":
            self = (try? RoomId(value)).map(Self.conversation) ?? .unavailable(storedID)
        case "space":
            self = (try? RoomId(value)).map(Self.space) ?? .unavailable(storedID)
        case "section":
            self = Int64(value).flatMap(ListSection.init(rawValue:)).map(Self.section) ?? .unavailable(storedID)
        case "tag":
            self = value.isEmpty ? .unavailable(storedID) : .tag(value)
        default:
            self = .unavailable(storedID)
        }
    }

    /// Re-resolves saved choices from the same snapshot as the feed. Unavailable scopes contribute no room.
    func rooms(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomNid] {
        switch self {
        case .conversation(let room):
            guard case .interned(let nid) = try snapshot.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot),
                meta.ownMembership == .joined || meta.ownMembership == .invited
            else { return [] }
            return [nid]
        case .space(let space):
            guard case .interned(let nid) = try snapshot.lookup(space), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot),
                meta.ownMembership == .joined
            else { return [] }
            let rooms = try SpaceChildren.descendants(of: space, in: snapshot)
            var found: [RoomNid] = []
            for room in rooms {
                if case .interned(let child) = try snapshot.lookup(room) { found.append(child) }
            }
            return found
        case .section(let section):
            return try snapshot.query(ActivityScopedRoomsQuery.section, String(section.rawValue))
        case .tag(let tag):
            return try snapshot.query(ActivityScopedRoomsQuery.tag, tag)
        case .unavailable:
            return []
        }
    }
}

/// A visible scope's identity and safe current label. The window localizes the room and section labels.
package struct ActivityScopeChoice: Sendable {
    /// The chosen scope, stored independently of its title.
    package let scope: ActivityScope
    /// The room or space's current accessible title.
    package let roomName: RoomDisplayName?
    /// The current user tag title.
    package let tagLabel: String?

    /// A picker derives all available conversations, spaces and tags from this account alone.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [ActivityScopeChoice] {
        var choices: [ActivityScopeChoice] = []
        for tag in try UserTagReads.tags(in: snapshot) {
            choices.append(ActivityScopeChoice(scope: .tag(tag.name.wireValue), roomName: nil, tagLabel: tag.displayName))
        }
        for row in try snapshot.query(ActivityScopeCatalogQuery.available, NoBindings()) {
            guard case .interned(let room) = try snapshot.identifier(of: row.room) else { continue }
            let name = try RoomSummaryRead.storedDisplayName(of: room, in: snapshot) ?? .roomId(room)
            let scope: ActivityScope = row.isSpace ? .space(room) : .conversation(room)
            choices.append(ActivityScopeChoice(scope: scope, roomName: name, tagLabel: nil))
        }
        // Home sections can scope future arrivals, but an empty account has nothing to narrow yet.
        if !choices.isEmpty {
            choices.append(contentsOf: ListSection.allCases.filter { $0 != .serverNotices }.map {
                ActivityScopeChoice(scope: .section($0), roomName: nil, tagLabel: nil)
            })
        }
        return choices
    }
}

/// Membership of Home sidebar sections and user tags, without reading timeline or preview text.
private enum ActivityScopedRoomsQuery: StoreQuery {
    case section
    case tag

    typealias Bindings = String
    typealias Row = RoomNid
    var module: SchemaModuleID { .notify }

    var sql: StaticString {
        switch self {
        case .section: "SELECT room_nid FROM room_list_entry WHERE section = CAST(?1 AS INTEGER)"
        case .tag: "SELECT room_nid FROM room_user_tag WHERE tag_name = ?1"
        }
    }
}

/// Reads available room identities before resolving their labels.
private enum ActivityScopeCatalogQuery: StoreQuery {
    case available
    typealias Bindings = NoBindings
    typealias Row = ActivityScopeCatalogRow
    var module: SchemaModuleID { .notify }

    var sql: StaticString {
        """
        SELECT r.room_nid, coalesce(s.kind, 1) = 2 FROM room_ref AS r
        JOIN room_meta AS m USING (room_nid)
        LEFT JOIN room_summary AS s USING (room_nid)
        WHERE m.own_membership IN (1, 2)
        ORDER BY r.room_id
        """
    }
}

/// One accessible conversation or space in the chooser.
private struct ActivityScopeCatalogRow: Sendable, SQLRowDecodable {
    let room: RoomNid
    let isSpace: Bool

    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        isSpace = try row.int64(1) != 0
    }
}
