package import FabricCore
package import FabricPresentation
package import FabricStore
package import FabricSync
package import Foundation

/// The spaces rail's live query (ES 1.8.2, DC 9.6): the joined top-level spaces in room-list order (spaces that are
/// not a displayed child of another joined space), each with its title and avatar, read in one snapshot.
///
/// It listens to summaries, the space graph and the list order, so a new space, a renamed one or a space moved under
/// another reaches the rail at the next frame.
nonisolated package struct SpacesRailDefinition: LiveQueryDefinition {
    /// The most spaces the rail shows.
    package static let limit = 200

    /// The definition.
    package init() {}

    /// The projections a rail item is made of.
    package var interest: Set<InputKind> {
        [.summary, .spaceGraph, .roomListOrder]
    }

    /// Any change of those projections concerns the rail.
    package func touches(_ changes: DirtySet, parameters: SpacesRailParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The top-level spaces with their summaries.
    package func read(_ parameters: SpacesRailParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [SpaceRailEntry] {
        let rows = try snapshot.query(TopLevelSpacesQuery.page, Int64(Self.limit))
        var entries: [SpaceRailEntry] = []
        entries.reserveCapacity(rows.count)
        for row in rows {
            entries.append(SpaceRailEntry(space: row.room, summary: try RoomSummaryRead.summary(of: row.room, in: snapshot)))
        }
        return entries
    }

    /// The rail's items and their diff from what the rail shows.
    package func build(_ page: [SpaceRailEntry], parameters: SpacesRailParameters, prior: Prior<SpacesRailOutput>) -> SpacesRailOutput {
        let items = page.compactMap { entry -> SpaceRailItem? in
            guard case .summarised(let summary) = entry.summary else {
                return nil
            }
            return SpaceRailItem(id: entry.space, title: RoomTitle(summary.displayName, locale: parameters.locale), avatar: summary.avatar)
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
nonisolated package struct SpaceRailEntry: Sendable {
    /// The space.
    package let space: RoomId
    /// Its summary.
    package let summary: RoomSummaryLookup
}

/// One space as the rail shows it.
nonisolated package struct SpaceRailItem: Sendable, Identifiable, Equatable {
    /// The space.
    package let id: RoomId
    /// Its title.
    package let title: RoomTitle
    /// Its photo, if it has one.
    package let avatar: MxcUri?

    /// The space `id` titled `title`, with its photo `avatar`.
    package init(id: RoomId, title: RoomTitle, avatar: MxcUri? = nil) {
        self.id = id
        self.title = title
        self.avatar = avatar
    }
}

/// What the rail's builder produces.
nonisolated package struct SpacesRailOutput: Sendable {
    /// The spaces, in list order.
    package let items: [SpaceRailItem]
    /// The change from the spaces shown before.
    package let diff: ListDiff
}

/// One top-level space's room ID.
nonisolated struct TopLevelSpaceRow: Sendable, SQLRowDecodable {
    /// The space.
    let room: RoomId

    /// Decodes the room ID; one that no longer validates is a corrupt row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        do {
            room = try RoomId(text)
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

/// The joined top-level spaces in list order: listed rooms whose summary kind is a space and that no other space's
/// closure contains.
nonisolated enum TopLevelSpacesQuery: StoreQuery {
    /// The page.
    case page

    /// The limit.
    typealias Bindings = Int64
    /// One space.
    typealias Row = TopLevelSpaceRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id
        FROM room_list_entry AS e
        JOIN room_summary AS s ON s.room_nid = e.room_nid
        JOIN room_ref AS r ON r.room_nid = e.room_nid
        WHERE s.kind = 2
          AND NOT EXISTS (SELECT 1 FROM space_closure AS c WHERE c.room_nid = e.room_nid AND c.space_nid <> e.room_nid)
        ORDER BY e.sort_key
        LIMIT ?1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// The rail reads it at frames that concern it.
    var heat: StatementHeat { .hot }
}
